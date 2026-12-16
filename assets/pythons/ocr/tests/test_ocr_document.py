"""One PDF through the page pipeline: page check -> OCR the scanned pages -> lay the text layers over them ->
save as a new file that starts with the original's exact bytes -> check every layer reads back.

Most tests use FakeEngine (no OCR model, fast); the last ones run PP-OCRv6 for real.
"""
import hashlib
import os
import sys
from pathlib import Path

import fitz
import pytest
from PIL import Image

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import fixtures as fx  # noqa: E402
import ocr_document as document_module  # noqa: E402
from ocr_document import DocumentError, PagePool, ocr_document  # noqa: E402
from ocr_engine import EngineSpec, PageOcr, PpOcrEngine  # noqa: E402


class FakeEngine:
    """Writes a fixed invisible text layer the size of the image; fails on the calls listed in fail_calls."""

    def __init__(self, name='fake', words=('fake', 'layer', 'words'), fail_calls=()):
        self.name = name
        self.words = words
        self.fail_calls = set(fail_calls)
        self.calls = 0

    def ocr(self, image_path, dpi, out_pdf):
        call = self.calls
        self.calls += 1
        if call in self.fail_calls:
            raise RuntimeError('boom')
        with Image.open(image_path) as im:
            w, h = im.size[0] * 72 / dpi, im.size[1] * 72 / dpi
        d = fitz.open()
        p = d.new_page(width=w, height=h)
        p.insert_text((72, 100), ' '.join(self.words), fontsize=12, render_mode=3)
        d.save(str(out_pdf))
        d.close()
        return PageOcr(text_pdf=Path(out_pdf), text=' '.join(self.words), confidence=90.0,
                       words=len(self.words), seconds=0.01, engine=self.name)


def md5(path):
    return hashlib.md5(Path(path).read_bytes()).hexdigest()


@pytest.fixture
def src(tmp_path):
    return fx.sample_pdf(tmp_path / 'source.pdf')   # text, scan + stamp, sideways scan, blank


def run(src, tmp_path, engine=None, **kw):
    return ocr_document(src, tmp_path / 'out.pdf', engine=engine or FakeEngine(), work_dir=tmp_path / 'work', **kw)


def page_words(path, index):
    with fitz.open(str(path)) as d:
        return {w[4] for w in d[index].get_text('words')}


def test_only_scanned_pages_are_read(src, tmp_path):
    engine = FakeEngine()
    res = run(src, tmp_path, engine)
    assert res.status == 'done'
    assert res.page_count == 4
    assert res.kinds == ['text', 'scan', 'scan', 'blank']
    assert res.ocr_pages == [1, 2]
    assert res.skipped == {0: 'text', 3: 'blank'}
    assert engine.calls == 2
    assert res.output == tmp_path / 'out.pdf'
    with fitz.open(str(src)) as a, fitz.open(str(res.output)) as b:
        assert b.page_count == 4
        assert b[0].get_text() == a[0].get_text()          # born-digital text untouched
    assert {'fake', 'layer', 'words'} <= page_words(res.output, 1)
    assert {'fake', 'layer', 'words'} <= page_words(res.output, 2)  # the sideways page too
    assert 'Page' in page_words(res.output, 1)                     # its stamp is kept


def test_new_file_starts_with_the_original_bytes_and_the_source_is_untouched(src, tmp_path):
    before = md5(src)
    res = run(src, tmp_path)
    assert md5(src) == before
    assert res.incremental is True
    assert res.original_intact is True
    assert res.output.read_bytes().startswith(src.read_bytes())


def test_pages_look_the_same_after_ocr(src, tmp_path):
    res = run(src, tmp_path)
    with fitz.open(str(src)) as a, fitz.open(str(res.output)) as b:
        for i in range(4):
            assert a[i].get_pixmap(dpi=40).samples == b[i].get_pixmap(dpi=40).samples


def test_progress_events_come_in_order(src, tmp_path):
    seen = []
    run(src, tmp_path, on_event=lambda kind, data: seen.append((kind, data)))
    events = [(k, d.get('page')) for k, d in seen]
    kinds = [k for k, _ in events]
    assert kinds[0] == 'step' and kinds[1] == 'document_start'
    assert kinds[-1] == 'document_done'
    assert ('page_skipped', 0) in events and ('page_skipped', 3) in events
    for p in (1, 2):
        assert events.index(('page_start', p)) < events.index(('page_done', p))
    steps = [d['step'] for k, d in seen if k == 'step']
    assert steps == ['checking pages', 'reading pages', 'building searchable pdf', 'verifying']


def test_document_start_event_gives_the_counts(src, tmp_path):
    starts = []
    run(src, tmp_path, on_event=lambda kind, data: starts.append(data) if kind == 'document_start' else None)
    assert starts == [{'page': None, 'page_count': 4, 'to_ocr': 2, 'kinds': ['text', 'scan', 'scan', 'blank']}]


def test_only_selected_pages_are_read(src, tmp_path):
    engine = FakeEngine()
    res = run(src, tmp_path, engine, pages=[2])
    assert engine.calls == 1
    assert res.ocr_pages == [2]
    assert res.skipped[1] == 'not selected'


def test_stop_keeps_finished_pages_and_resume_reads_only_the_rest(src, tmp_path):
    first = FakeEngine()
    done = []
    res = run(src, tmp_path, first,
              on_event=lambda kind, data: done.append(data['page']) if kind == 'page_done' else None,
              should_stop=lambda: len(done) >= 1)
    assert res.status == 'stopped'
    assert res.ocr_pages == [1]
    assert res.output is None
    assert not (tmp_path / 'out.pdf').exists()

    second = FakeEngine()
    res = run(src, tmp_path, second)
    assert second.calls == 1                       # page 1 came from the work folder
    assert res.status == 'done'
    assert res.ocr_pages == [1, 2]


def test_a_failed_page_is_read_again_by_the_fallback_engine(src, tmp_path):
    res = run(src, tmp_path, FakeEngine(fail_calls={0}), fallback=FakeEngine(name='fallback'))
    assert res.status == 'done'
    assert res.page_info[1]['engine'] == 'fallback'
    assert res.page_info[2]['engine'] == 'fake'


def test_a_page_both_engines_fail_on_is_reported_and_the_rest_is_saved(src, tmp_path):
    res = run(src, tmp_path, FakeEngine(fail_calls={0}), fallback=FakeEngine(name='fallback', fail_calls={0}))
    assert res.status == 'done_with_errors'
    assert res.failed_pages == {1: 'boom'}
    assert res.ocr_pages == [2]
    assert res.output.exists()


def test_when_every_page_fails_no_file_is_written(src, tmp_path):
    res = run(src, tmp_path, FakeEngine(fail_calls={0, 1}))
    assert res.status == 'failed'
    assert res.output is None
    assert not (tmp_path / 'out.pdf').exists()


def test_a_pdf_with_nothing_to_read_writes_no_new_file(tmp_path):
    doc = fitz.open()
    fx.text_page(doc)
    fx.blank_page(doc)
    src = fx.save(doc, tmp_path / 'digital.pdf')
    engine = FakeEngine()
    res = run(src, tmp_path, engine)
    assert res.status == 'nothing_to_do'
    assert engine.calls == 0
    assert res.output is None
    assert not (tmp_path / 'out.pdf').exists()


def test_a_layer_that_does_not_read_back_stops_the_save(src, tmp_path, monkeypatch):
    monkeypatch.setattr(document_module, 'graft_text_layer', lambda page, path: None)   # a broken layer step
    with pytest.raises(DocumentError, match='text layer check failed'):
        run(src, tmp_path)
    assert not (tmp_path / 'out.pdf').exists()


def test_a_damaged_pdf_is_refused(tmp_path):
    bad = tmp_path / 'bad.pdf'
    bad.write_bytes(b'%PDF-1.4\n%garbage that is not a pdf body')
    with pytest.raises(DocumentError, match='cannot open'):
        run(bad, tmp_path)


def test_a_password_protected_pdf_is_refused(tmp_path):
    doc = fitz.open()
    fx.scan_page(doc)
    locked = tmp_path / 'locked.pdf'
    doc.save(str(locked), encryption=fitz.PDF_ENCRYPT_AES_256, owner_pw='o', user_pw='u')
    doc.close()
    with pytest.raises(DocumentError, match='password'):
        run(locked, tmp_path)


def test_the_output_may_not_overwrite_the_source(src, tmp_path):
    with pytest.raises(ValueError):
        ocr_document(src, src, engine=FakeEngine(), work_dir=tmp_path / 'work')


# ---- real engine -------------------------------------------------------------------------------------------------

def test_ppocr_end_to_end_makes_both_scans_searchable(src, tmp_path):
    res = run(src, tmp_path, PpOcrEngine())
    assert res.status == 'done'
    for p in (1, 2):                                        # page 2 is stored sideways (/Rotate 270)
        words = page_words(res.output, p)
        assert len(set(fx.words_of()) & words) / len(set(fx.words_of())) >= 0.9, (p, words)
        assert res.page_info[p]['confidence'] >= 80
    assert res.original_intact is True


def test_two_workers_give_the_same_pages(src, tmp_path):
    res = ocr_document(src, tmp_path / 'out.pdf', engine=EngineSpec('ppocr'), work_dir=tmp_path / 'work', workers=2)
    assert res.status == 'done'
    assert res.ocr_pages == [1, 2]
    assert {'Invoice', 'Exhibit'} <= page_words(res.output, 2)


# ---- P1: one set of reading processes for many files; P2: a stop never loses or fails a page (2026-12-16) ----------

def _child_stats():
    import ocr_document as d
    return os.getpid(), d._POOL.get('inits')


def _models_loaded():
    from ocrmypdf.rapidocr import engine as rapid
    return len(getattr(rapid._thread_engines, 'engines', None) or {})


def _signal_state():
    import signal as s
    return s.getsignal(s.SIGINT) == s.SIG_IGN, s.getsignal(s.SIGTERM) == s.SIG_IGN


def test_a_page_pool_reads_many_files_and_builds_its_engines_once(src, tmp_path, monkeypatch):
    # P1: a new pool per file loaded PP-OCRv6 again in every process for every file
    import ocr_document as od
    pool = PagePool(EngineSpec('ppocr'), None, 2)
    try:
        # measured on 46.202: RapidOCR loads PP-OCRv6 on a process's first page, so the first file a process read
        # was 7 s slower; the models now load while the pool starts, every process side by side
        assert {pool.submit(_models_loaded).result() for _ in range(4)} == {1}

        def no_new_pool(*a, **k):
            raise AssertionError('a new pool was made for a file')
        monkeypatch.setattr(od, 'ProcessPoolExecutor', no_new_pool)
        for n in (1, 2):
            res = ocr_document(src, tmp_path / f'out{n}.pdf', engine=EngineSpec('ppocr'), work_dir=tmp_path / f'work{n}',
                               workers=2, pool=pool)
            assert res.status == 'done' and res.ocr_pages == [1, 2]
        stats = {pool.submit(_child_stats).result() for _ in range(6)}
        assert {inits for _, inits in stats} == {1}
        assert len({pid for pid, _ in stats}) <= 2
    finally:
        pool.close()


def test_a_pool_made_for_other_engines_is_refused(src, tmp_path):
    pool = PagePool(EngineSpec('tesseract'), None, 2)
    try:
        with pytest.raises(ValueError, match='other engines'):
            ocr_document(src, tmp_path / 'out.pdf', engine=EngineSpec('ppocr'), work_dir=tmp_path / 'w', workers=2, pool=pool)
    finally:
        pool.close()


def test_reading_processes_ignore_stop_signals_so_the_main_process_decides():
    # P2: pm2 (tree kill) and Ctrl+C send the stop signal to every process of the worker; the pages in hand are finished
    pool = PagePool(EngineSpec('tesseract'), None, 2)
    try:
        assert pool.submit(_signal_state).result() == (True, True)
    finally:
        pool.close()


def test_a_page_that_fails_while_stopping_is_read_again_next_time(src, tmp_path):
    # P2: the stop signal also ends the tesseract program of the page in hand; that page is not "failed"
    stop = {'now': False}

    class KilledWithTheStop(FakeEngine):
        def ocr(self, image_path, dpi, out_pdf):
            stop['now'] = True
            raise RuntimeError('tesseract exit -2')

    events = []
    res = run(src, tmp_path, KilledWithTheStop(), on_event=lambda kind, data: events.append(kind),
              should_stop=lambda: stop['now'])
    assert res.status == 'stopped'
    assert res.failed_pages == {}
    assert 'page_failed' not in events
    again = FakeEngine()
    res = run(src, tmp_path, again)
    assert res.status == 'done' and again.calls == 2 and res.ocr_pages == [1, 2]


def test_a_new_pool_starts_all_its_reading_processes_at_once():
    # measured on 46.202 (2026-12-16): Python starts pool processes only when a page finds none idle, so the first
    # five small files each waited for new processes to load PP-OCRv6; all of them now load side by side, once
    pool = PagePool(EngineSpec('tesseract'), None, 3)
    try:
        assert len(pool._executor._processes) == 3
    finally:
        pool.close()
