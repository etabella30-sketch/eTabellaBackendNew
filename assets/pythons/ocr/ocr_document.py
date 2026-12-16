"""OCR one PDF, page by page, into a NEW file. The source file is never changed.

Steps (each reported through on_event, so the progress view can say what is happening):
  1. checking pages          - sort every page (text / scan / mixed / blank / sparse); only scans are read
  2. reading pages           - render each scanned page upright, OCR it, keep the result in work_dir
  3. building searchable pdf - copy the source and lay each text layer over its page; saved incrementally, so the
                               new file starts with the original's exact bytes and every page looks the same
  4. verifying               - every OCR word must read back from its page, or nothing is written

Pause / resume: should_stop() is asked before each page. Finished pages stay in work_dir (one .pdf + .json per
page, tied to the source file's checksum), so the next call reads only the pages still missing.

Events: on_event(kind, data) with kind one of step, document_start, page_skipped, page_start, page_done,
page_failed, document_done; data is a dict that always has 'page' (0-based, or None).
"""
import hashlib
import json
import os
import shutil
import signal
from concurrent.futures import FIRST_COMPLETED, ProcessPoolExecutor, wait
from concurrent.futures.process import BrokenProcessPool
from dataclasses import dataclass, field
from pathlib import Path

import fitz

from ocr_engine import EngineSpec, PageOcr, make_engine, render_page
from ocr_layer import graft_text_layer
from ocr_pages import classify_page, needs_ocr

#: Share of a page's OCR words that must read back from the saved file.
READ_BACK_MIN = 0.98


class DocumentError(Exception):
    """The PDF cannot be OCR'd (cannot be opened, password, or the result failed its check)."""


@dataclass
class DocumentResult:
    status: str                  # done | done_with_errors | stopped | nothing_to_do | failed
    page_count: int
    kinds: list
    ocr_pages: list = field(default_factory=list)     # pages with a text layer (so far, when stopped)
    skipped: dict = field(default_factory=dict)       # page -> reason ('text', 'blank', 'not selected', ...)
    failed_pages: dict = field(default_factory=dict)  # page -> error
    page_info: dict = field(default_factory=dict)     # page -> engine, confidence, words, seconds
    output: Path | None = None
    incremental: bool = False
    original_intact: bool = False


def _md5(path):
    h = hashlib.md5()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()


def _prepare_work_dir(work_dir, src, dpi):
    """Keep earlier page results only if they belong to this very file at this resolution."""
    work_dir.mkdir(parents=True, exist_ok=True)
    stamp = {'source_md5': _md5(src), 'dpi': dpi}
    marker = work_dir / 'source.json'
    if marker.exists():
        try:
            same = json.loads(marker.read_text(encoding='utf-8')) == stamp
        except ValueError:
            same = False
        if not same:
            for p in work_dir.glob('p*.*'):
                p.unlink()
    marker.write_text(json.dumps(stamp), encoding='utf-8')


def _page_base(work_dir, index):
    return work_dir / f'p{index:05d}'


def _load_done(work_dir, index):
    meta = _page_base(work_dir, index).with_suffix('.json')
    if not meta.exists():
        return None
    res = PageOcr.from_json(json.loads(meta.read_text(encoding='utf-8')), work_dir)
    if res.text_pdf is not None and not res.text_pdf.exists():
        return None
    return res


def _read_page(src, index, dpi, work_dir, engine, fallback):
    """Render + OCR one page; the result is saved in work_dir before it is returned."""
    base = _page_base(work_dir, index)
    png = render_page_from_file(src, index, dpi, base.with_suffix('.png'))
    try:
        try:
            res = engine.ocr(png, dpi, base.with_suffix('.pdf'))
        except Exception:
            if fallback is None:
                raise
            res = fallback.ocr(png, dpi, base.with_suffix('.pdf'))
    finally:
        png.unlink(missing_ok=True)
    base.with_suffix('.json').write_text(json.dumps(res.to_json()), encoding='utf-8')
    return res


def render_page_from_file(src, index, dpi, png):
    with fitz.open(str(src)) as doc:
        return render_page(doc[index], dpi, png)


# ---- worker processes (workers > 1) -------------------------------------------------------------------------------

_POOL = {}


def _pool_init(engine_spec, fallback_spec):
    # pm2 (tree kill) and Ctrl+C send the stop signal to every process of the worker. Only the main process decides:
    # it stops handing out pages, and the pages already in hand are finished and kept (P2, 2026-12-16).
    for name in ('SIGINT', 'SIGTERM'):
        sig = getattr(signal, name, None)
        if sig is not None:
            try:
                signal.signal(sig, signal.SIG_IGN)
            except (OSError, ValueError):
                pass
    _POOL['engine'] = make_engine(engine_spec)
    _POOL['fallback'] = make_engine(fallback_spec) if fallback_spec else None
    for engine in (_POOL['engine'], _POOL['fallback']):
        warm_up = getattr(engine, 'warm_up', None)
        if warm_up is not None:
            try:
                warm_up()
            except Exception:  # not fatal here: the first page reports the real reason (a missing model, ...)
                pass
    _POOL['inits'] = _POOL.get('inits', 0) + 1


def _pool_ready():
    return os.getpid()


def _pool_read(src, index, dpi, work_dir):
    try:
        return index, _read_page(src, index, dpi, Path(work_dir), _POOL['engine'], _POOL['fallback']), None
    except Exception as exc:  # reported back as a failed page, the run goes on
        return index, None, str(exc) or exc.__class__.__name__


class PagePool:
    """Reading processes kept from one file to the next (P1, 2026-12-16). Each process builds its engines once:
    loading PP-OCRv6 takes seconds, and a new pool per file paid that again in every process for every file.
    Close it when the worker stops or has been idle a while. A pool whose process died is marked broken."""

    def __init__(self, engine, fallback, workers):
        if not isinstance(engine, EngineSpec) or (fallback is not None and not isinstance(fallback, EngineSpec)):
            raise ValueError('workers > 1 needs EngineSpec engines')
        self.engine, self.fallback, self.workers = engine, fallback, int(workers)
        self.broken = False
        self._executor = ProcessPoolExecutor(max_workers=self.workers, initializer=_pool_init,
                                             initargs=(engine, fallback))
        # Python starts a pool process only when a page finds none idle, so small files each waited for new ones to
        # load PP-OCRv6 (13-16 s a file on 46.202 instead of 6-8). Every process starts now and loads side by side.
        try:
            for ready in [self._executor.submit(_pool_ready) for _ in range(self.workers)]:
                ready.result()
        except BrokenProcessPool:
            self.broken = True
            self._executor.shutdown(wait=False, cancel_futures=True)
            raise

    def matches(self, engine, fallback, workers):
        return (self.engine, self.fallback, self.workers) == (engine, fallback, int(workers))

    def submit(self, fn, *args):
        try:
            return self._executor.submit(fn, *args)
        except BrokenProcessPool:
            self.broken = True
            raise

    def close(self):
        self._executor.shutdown(wait=True, cancel_futures=True)


# ---- the document -------------------------------------------------------------------------------------------------

def _info(res):
    return {'engine': res.engine, 'confidence': res.confidence, 'words': res.words, 'seconds': res.seconds}


def _words(text):
    return [w for w in text.split() if w]


def ocr_document(src, dst, *, engine, work_dir, fallback=None, pages=None, dpi=300, workers=1,
                 on_event=None, should_stop=None, pool=None):
    """OCR the scanned pages of `src` into the new file `dst`. See the module notes for the steps.

    engine / fallback: an engine object (with .name and .ocr) or an EngineSpec. workers > 1 needs EngineSpecs
    (each process builds its own engine). pages: 0-based page numbers to consider, or None for all.
    pool: a PagePool made for these engines and workers, kept by the caller for the next file (else one is made
    for this file and closed at its end)."""
    src, dst, work_dir = Path(src), Path(dst), Path(work_dir)
    if src.resolve() == dst.resolve():
        raise ValueError('the searchable copy must be a new file: the original is kept')
    emit = on_event or (lambda kind, data: None)
    stop = should_stop or (lambda: False)

    emit('step', {'page': None, 'step': 'checking pages'})
    try:
        doc = fitz.open(str(src))
    except Exception as exc:
        # the library's own message is only the local file path: users get the reason, not the worker's folders
        raise DocumentError('cannot open the PDF: the file is damaged or is not a PDF') from exc
    try:
        if doc.needs_pass:
            raise DocumentError('the PDF is protected by a password')
        if not doc.is_pdf or doc.page_count == 0:
            raise DocumentError('cannot open the PDF: it has no pages')
        kinds = [classify_page(p).kind for p in doc]
    finally:
        doc.close()
    count = len(kinds)
    if pages is None:
        chosen = set(range(count))
    else:
        chosen = set(pages)
        if any(p < 0 or p >= count for p in chosen):
            raise ValueError(f'pages must be within 0-{count - 1}')
    to_read = [i for i in range(count) if i in chosen and needs_ocr(kinds[i])]
    result = DocumentResult('done', count, kinds)
    for i in range(count):
        if i not in to_read:
            result.skipped[i] = kinds[i] if i in chosen else 'not selected'
    emit('document_start', {'page': None, 'page_count': count, 'to_ocr': len(to_read), 'kinds': kinds})
    for i, why in result.skipped.items():
        emit('page_skipped', {'page': i, 'reason': why})
    if not to_read:
        result.status = 'nothing_to_do'
        emit('document_done', {'page': None, 'status': result.status})
        return result

    # 2. reading pages
    emit('step', {'page': None, 'step': 'reading pages'})
    _prepare_work_dir(work_dir, src, dpi)
    done = {}

    def finished(i, res, error):
        if error is not None:
            if stop():
                # the stop signal also ends the page in hand (tesseract is a program of its own): not a failure,
                # the page is read again when the file is taken up again (P2, 2026-12-16)
                return
            result.failed_pages[i] = error
            emit('page_failed', {'page': i, 'error': error})
        else:
            done[i] = res
            emit('page_done', {'page': i, **_info(res)})

    todo = []
    for i in to_read:
        res = _load_done(work_dir, i)
        if res is not None:
            done[i] = res
            emit('page_done', {'page': i, 'resumed': True, **_info(res)})
        else:
            todo.append(i)

    stopped = False
    if workers <= 1:
        eng = make_engine(engine) if isinstance(engine, EngineSpec) else engine
        fb = make_engine(fallback) if isinstance(fallback, EngineSpec) else fallback
        for i in todo:
            if stop():
                stopped = True
                break
            emit('page_start', {'page': i})
            try:
                finished(i, _read_page(src, i, dpi, work_dir, eng, fb), None)
            except Exception as exc:
                finished(i, None, str(exc) or exc.__class__.__name__)
    else:
        if not isinstance(engine, EngineSpec) or (fallback is not None and not isinstance(fallback, EngineSpec)):
            raise ValueError('workers > 1 needs EngineSpec engines')
        own = pool is None
        if own:
            pool = PagePool(engine, fallback, workers)
        elif not pool.matches(engine, fallback, workers):
            raise ValueError('the page pool was made for other engines or another number of workers')
        queue = list(todo)
        try:
            running = set()
            while queue or running:
                while queue and len(running) < workers and not stopped:
                    if stop():
                        stopped = True
                        break
                    i = queue.pop(0)
                    emit('page_start', {'page': i})
                    running.add(pool.submit(_pool_read, str(src), i, dpi, str(work_dir)))
                if stopped:
                    queue.clear()          # pages already running finish and are kept for the next call
                if not running:
                    break
                ready, running = wait(running, return_when=FIRST_COMPLETED)
                for fut in ready:
                    finished(*fut.result())
        except BrokenProcessPool:
            pool.broken = True             # a reading process died: the caller makes a new pool
            raise
        finally:
            if own:
                pool.close()

    result.ocr_pages = sorted(i for i, r in done.items() if r.text_pdf is not None)
    for i, r in done.items():
        result.page_info[i] = _info(r)
        if r.text_pdf is None:
            result.skipped[i] = 'no text found'
    if stopped:
        result.status = 'stopped'
        emit('document_done', {'page': None, 'status': result.status})
        return result
    if not result.ocr_pages:
        result.status = 'failed' if result.failed_pages else 'nothing_to_do'
        emit('document_done', {'page': None, 'status': result.status})
        return result

    # 3. building searchable pdf
    emit('step', {'page': None, 'step': 'building searchable pdf'})
    partial = dst.with_name(dst.name + '.partial')
    shutil.copyfile(src, partial)
    try:
        out = fitz.open(str(partial))
        result.incremental = bool(out.can_save_incrementally())
        for i in result.ocr_pages:
            graft_text_layer(out[i], done[i].text_pdf)
        if result.incremental:
            out.save(str(partial), incremental=True, encryption=fitz.PDF_ENCRYPT_KEEP)
            out.close()
        else:  # a repaired (damaged) file cannot be appended to: write it whole
            full = dst.with_name(dst.name + '.full')
            out.save(str(full), garbage=0)
            out.close()
            os.replace(full, partial)

        # 4. verifying
        emit('step', {'page': None, 'step': 'verifying'})
        with fitz.open(str(partial)) as check:
            if check.page_count != count:
                raise DocumentError(f'text layer check failed: {check.page_count} pages instead of {count}')
            for i in result.ocr_pages:
                want = _words(done[i].text)
                have = {w[4] for w in check[i].get_text('words')}
                share = sum(1 for w in want if w in have) / len(want) if want else 1.0
                if share < READ_BACK_MIN:
                    raise DocumentError(f'text layer check failed on page {i + 1} '
                                        f'({share:.0%} of its words read back)')
        size = src.stat().st_size
        with open(src, 'rb') as a, open(partial, 'rb') as b:
            result.original_intact = result.incremental and a.read() == b.read(size)
        os.replace(partial, dst)
    except BaseException:
        partial.unlink(missing_ok=True)
        raise
    result.output = dst
    result.status = 'done_with_errors' if result.failed_pages else 'done'
    emit('document_done', {'page': None, 'status': result.status})
    return result


def clear_work_dir(work_dir):
    """Remove a document's page results once its searchable copy is safely stored."""
    shutil.rmtree(work_dir, ignore_errors=True)
