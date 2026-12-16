"""eTabella OCR worker (Phase 1, 2026-12-16): takes OCR jobs from the database queue and runs them page by page.

One job = one document of one OCR run (Admin > Processes). For each job:
  claim (et_ocr3_claim) -> download the original (cFVer, else the oldest stored version) -> ocr_document, reporting
  every step and page (et_ocr3_progress) -> save the searchable copy as a NEW version of the same file (the original
  stays: decision D1) -> finish (et_ocr3_finish).

Pause / resume / cancel: the answer to every progress report and heartbeat says whether to stop. The worker stops
between pages; a paused job goes back to the queue (cResult 'requeue') with its downloaded source and finished
pages kept in the work folder, so the next run reads only the pages still missing. A cancelled job keeps nothing.

Nothing here deletes or overwrites a stored file or a database row. Progress and log lines never carry document text.
Run:  ionice -c3 nice -n19 python ocr_worker.py [--env-file PATH] [--once]
"""
import argparse
import json
import logging
import os
import re
import shutil
import signal
import socket
import tempfile
import threading
import time
import uuid
from concurrent.futures.process import BrokenProcessPool
from dataclasses import dataclass, field
from pathlib import Path

import fitz

from ocr_document import DocumentError, PagePool, ocr_document
from ocr_engine import EngineSpec
from ocr_pages import parse_page_range
from ocr_storage import FileChanged, StorageError

VERSION = '2026.12.16'
log = logging.getLogger('etabella.ocr')

#: stop reasons that end the job here (everything else, such as a pause, puts it back in the queue)
FINAL_STOPS = ('lost', 'cancelled')
_LANGUAGE = frozenset('abcdefghijklmnopqrstuvwxyz_')


class JobError(Exception):
    """A reason the file cannot be read that is shown to the user as it is."""


@dataclass
class Settings:
    worker_id: str
    work_dir: Path
    slots: int = 1
    dpi: int = 300
    flush_seconds: float = 2.0
    heartbeat_seconds: float = 30.0
    idle_seconds: float = 10.0
    model_dir: str | None = None
    pool_idle_seconds: float = 300.0     # P1: reading processes (models loaded) are let go after this long idle
    fixed_id: bool = False               # P2: OCR_WORKER_ID set, so a restart takes back the file in hand at once
    extra: dict = field(default_factory=dict)

    @classmethod
    def from_env(cls, env=None):
        env = os.environ if env is None else env
        slots = int(env.get('OCR_SLOTS') or max(1, (os.cpu_count() or 2) - 1))
        dpi = int(env.get('OCR_DPI') or 300)
        pool_idle = float(env.get('OCR_POOL_IDLE_SECONDS') or 300)
        if slots < 1 or not 72 <= dpi <= 600 or pool_idle < 0:
            raise ValueError('OCR_SLOTS must be 1 or more, OCR_DPI 72-600 and OCR_POOL_IDLE_SECONDS 0 or more')
        fixed = (env.get('OCR_WORKER_ID') or '').strip()
        return cls(
            worker_id=(fixed or f'{socket.gethostname()}-{os.getpid()}')[:100],
            fixed_id=bool(fixed), pool_idle_seconds=pool_idle,
            work_dir=Path(env.get('OCR_WORK_DIR') or Path(tempfile.gettempdir()) / 'etabella-ocr'),
            slots=slots, dpi=dpi,
            flush_seconds=float(env.get('OCR_FLUSH_SECONDS') or 2),
            heartbeat_seconds=float(env.get('OCR_HEARTBEAT_SECONDS') or 30),
            idle_seconds=float(env.get('OCR_IDLE_SECONDS') or 10),
            model_dir=env.get('OCR_MODEL_DIR') or None,
        )


def default_specs(settings):
    """cEngine 'ppocr' (default, owner 12-16): PP-OCRv6 small, Tesseract fast for a page it cannot read.
    'tesseract': Tesseract fast only (the Quick choice)."""
    def specs_for(job):
        langs = tuple(l for l in str(job.get('cLanguages') or 'eng').replace(',', '+').split('+') if l) or ('eng',)
        if any(not l or set(l) - _LANGUAGE or len(l) > 12 for l in langs):
            raise JobError('The OCR languages are not valid.')
        tess = EngineSpec('tesseract', langs)
        if (job.get('cEngine') or 'ppocr') == 'tesseract':
            return tess, None
        return EngineSpec('ppocr', langs, model_dir=settings.model_dir), tess
    return specs_for


class Heartbeat:
    """Tells the database every `every` seconds that the worker (and its job) is alive; passes a stop request on."""

    def __init__(self, db, worker_id, job_id, every, on_stop, extra=None):
        self.db, self.worker_id, self.job_id, self.every = db, worker_id, job_id, every
        self.on_stop, self.extra = on_stop, dict(extra or {})
        self._halt = threading.Event()
        self._thread = threading.Thread(target=self._loop, name='ocr-heartbeat', daemon=True)

    def start(self):
        self._thread.start()

    def stop(self):
        self._halt.set()
        if self._thread.is_alive():
            self._thread.join(timeout=5)

    def _loop(self):
        while not self._halt.wait(self.every):
            try:
                answer = self.db.one('ocr3_heartbeat', {'cWorker': self.worker_id, 'nJobid': self.job_id, **self.extra})
                if answer.get('bStop'):
                    self.on_stop(answer.get('cStop') or 'paused')
            except Exception as error:  # the next beat tries again; the job goes on meanwhile
                log.warning('heartbeat failed: %s', error.__class__.__name__)


class Progress:
    """Collects what happens on one job and reports it (et_ocr3_progress): the step, counts, the page shown as
    current, one row per page and short log lines. Reports at most every flush_seconds, and at once on a new step."""

    def __init__(self, db, job_id, worker_id, filename, flush_seconds, scrub=None):
        self.db, self.job_id, self.worker_id = db, job_id, worker_id
        self.scrub = scrub or (lambda text: text)
        self.filename = filename or 'document'
        self.flush_seconds = flush_seconds
        self.stop_reason = None
        self.kinds = []
        self.page_count = None
        self.to_ocr = None
        self.done = 0
        self.failed = 0
        self.conf = []
        self._fields, self._pages, self._events = {}, [], []
        self._last = 0.0
        self._lock = threading.Lock()

    # ---- stop requests (progress answers, heartbeat thread, shutdown) ----
    def request_stop(self, reason):
        with self._lock:
            if self.stop_reason == 'lost' or (self.stop_reason == 'cancelled' and reason != 'lost'):
                return
            self.stop_reason = reason

    def should_stop(self):
        self.flush(force=False)
        return self.stop_reason is not None

    # ---- what happened ----
    def event(self, text, level='info', page=None):
        self._events.append({'cText': text[:500], 'cLevel': level, **({'nPage': page} if page else {})})

    def step(self, name):
        self._fields['cStep'] = name
        self.flush(force=True)

    def on_event(self, kind, data):
        i = data.get('page')
        n = i + 1 if i is not None else None
        if kind == 'step':
            self.step(data['step'])
            return
        if kind == 'document_start':
            self.kinds = list(data.get('kinds') or [])
            self.page_count, self.to_ocr = data.get('page_count'), data.get('to_ocr')
            self._fields.update(nPageCount=self.page_count, nToOcr=self.to_ocr)
            left = (self.page_count or 0) - (self.to_ocr or 0)
            self.event(f'{self.page_count} pages: {self.to_ocr} to read, {left} not needing OCR.')
            self.flush(force=True)
            return
        if kind == 'page_skipped':
            kind_of = self._kind(i)
            reason = data.get('reason')
            self._pages.append({'nPage': n, 'cKind': kind_of, 'cStatus': 'skipped',
                                'cError': None if reason == kind_of else reason})
        elif kind == 'page_start':
            # reported at once, like a step: the stop check has just flushed, so a throttled report would show the
            # previous page as the one being read for as long as this page takes (e2e 2026-12-16)
            self._fields.update(nCurrentPage=n, cCurrent=f'{self.filename} - page {n} of {self.page_count}')
            self.flush(force=True)
            return
        elif kind == 'page_done':
            self.done += 1
            conf = data.get('confidence')
            if conf is not None and data.get('words'):
                self.conf.append(float(conf))
            self._pages.append({'nPage': n, 'cKind': self._kind(i), 'cStatus': 'done',
                                'nConf': None if conf is None else round(float(conf), 1), 'nWords': data.get('words'),
                                'nSeconds': None if data.get('seconds') is None else round(float(data['seconds']), 2),
                                'cEngine': data.get('engine')})
            if data.get('resumed'):
                self.event(f'Page {n} already read before the pause.', page=n)
            else:
                self.event(f'Page {n} read: {data.get("words") or 0} words, {conf or 0:.0f}% confidence, '
                           f'{data.get("seconds") or 0:.1f} s.', page=n)
            self._fields.update(nPagesDone=self.done, nConf=self.mean_conf())
        elif kind == 'page_failed':
            self.failed += 1
            error = self.scrub(str(data.get('error') or 'error'))[:300]
            self._pages.append({'nPage': n, 'cKind': self._kind(i), 'cStatus': 'failed', 'cError': error})
            self.event(f'Page {n} could not be read: {error}', level='warn', page=n)
            self._fields['nPagesFailed'] = self.failed
        self.flush(force=False)

    def _kind(self, i):
        return self.kinds[i] if i is not None and i < len(self.kinds) else None

    def mean_conf(self):
        return round(sum(self.conf) / len(self.conf), 1) if self.conf else None

    # ---- reporting ----
    def flush(self, force=True):
        if not (self._fields or self._pages or self._events):
            return
        if not force and time.monotonic() - self._last < self.flush_seconds:
            return
        params = {'nJobid': self.job_id, 'cWorker': self.worker_id, **self._fields}
        if self._pages:
            params['jPages'] = self._pages
        if self._events:
            params['jEvents'] = self._events
        self._fields, self._pages, self._events = {}, [], []
        self._last = time.monotonic()
        answer = self.db.one('ocr3_progress', params)
        if answer.get('bStop'):
            self.request_stop(answer.get('cStop') or 'paused')
        elif int(answer.get('msg') or 0) != 1:
            self.request_stop('lost')

    def finish_params(self, result, new_version=None, error=None):
        return {'nJobid': self.job_id, 'cWorker': self.worker_id, 'cResult': result, 'cNewVer': new_version,
                'nPageCount': self.page_count, 'nToOcr': self.to_ocr, 'nPagesDone': self.done,
                'nPagesFailed': self.failed, 'nConf': self.mean_conf(), 'cError': error}


class JobRunner:
    def __init__(self, db, storage, settings, specs_for=None, hb_db=None):
        self.db, self.storage, self.settings = db, storage, settings
        self.specs_for = specs_for or default_specs(settings)
        self.hb_db = hb_db
        self._current = None
        self._pool = None

    # ---- reading processes (P1, 2026-12-16): one pool for every file while the engines stay the same -------------
    def pool_for(self, engine, fallback):
        """The pool for these engines: kept from the last file, replaced when the engines differ or a process died.
        None with one slot (pages are read in this process; its engines are kept by make_engine)."""
        slots = self.settings.slots
        if slots <= 1 or not isinstance(engine, EngineSpec) or (fallback is not None
                                                                and not isinstance(fallback, EngineSpec)):
            return None
        if self._pool is not None and (self._pool.broken or not self._pool.matches(engine, fallback, slots)):
            self.close_pool()
        if self._pool is None:
            self._pool = PagePool(engine, fallback, slots)
        return self._pool

    def has_pool(self):
        return self._pool is not None

    def close_pool(self):
        pool, self._pool = self._pool, None
        if pool is not None:
            try:
                pool.close()
            except Exception as error:
                log.warning('closing the reading processes: %s', error.__class__.__name__)

    def request_stop(self, reason='shutdown'):
        """Stops the job in hand between pages (it goes back to the queue)."""
        if self._current is not None:
            self._current.request_stop(reason)

    def run_job(self, job):
        """Answers what became of it: done, partial, skipped, failed, requeue, cancelled, lost or refused."""
        try:
            job_id = str(uuid.UUID(str(job.get('nJobid'))))
        except (TypeError, ValueError):
            log.error('refused a job with an id that is not a uuid')
            return 'refused'
        started = time.monotonic()
        progress = Progress(self.db, job_id, self.settings.worker_id, job.get('cFilename'), self.settings.flush_seconds,
                            scrub=lambda text: scrub_paths(text, self.settings.work_dir))
        self._current = progress
        heartbeat = None
        if self.hb_db is not None:
            heartbeat = Heartbeat(self.hb_db, self.settings.worker_id, job_id, self.settings.heartbeat_seconds,
                                  progress.request_stop, {'nSlots': self.settings.slots, 'cVersion': VERSION})
            heartbeat.start()
        job_dir = Path(self.settings.work_dir) / 'jobs' / job_id
        try:
            outcome = self._run(job, progress, job_dir)
        finally:
            if heartbeat:
                heartbeat.stop()
            self._current = None
        log.info('job %s: %s, %s of %s pages read, %.0f s', job_id, outcome, progress.done, progress.to_ocr,
                 time.monotonic() - started)
        return outcome

    def _ocr(self, src, dst, **kw):
        try:
            pool = self.pool_for(kw.get('engine'), kw.get('fallback'))
            return ocr_document(src, dst, pool=pool, **kw)
        except BrokenProcessPool as error:
            self.close_pool()
            raise JobError('An OCR process stopped while reading this file (the server may be short of memory). '
                           'Run OCR on it again.') from error

    def _run(self, job, progress, job_dir):
        try:
            return self._read_and_save(job, progress, job_dir)
        except (JobError, DocumentError, StorageError) as error:
            reason = scrub_paths(str(error) or error.__class__.__name__, self.settings.work_dir)
        except Exception as error:
            log.exception('job %s stopped with an error', progress.job_id)
            reason = f'OCR stopped with an error ({error.__class__.__name__}).'
        if progress.stop_reason == 'lost':
            shutil.rmtree(job_dir, ignore_errors=True)
            return 'lost'
        progress.event(reason, level='error')
        self._finish(progress, job_dir, 'failed', error=reason)
        return 'failed'

    def _finish(self, progress, job_dir, result, new_version=None, error=None, keep=False):
        try:
            progress.flush(force=True)
        except Exception:
            log.warning('job %s: last progress report failed', progress.job_id)
        params = progress.finish_params(result, new_version, error)
        if new_version:  # kept until the database has it, so a repeat does not save the copy twice
            _write_state(job_dir, {**_read_state(job_dir), 'finish': params})
        return self._send_finish(params, job_dir, keep)

    def _send_finish(self, params, job_dir, keep=False):
        """True when the database took it. A refused report of a saved copy keeps its note in the work folder, so the
        next worker on this job reports the copy instead of reading the file again."""
        answer = self.db.one('ocr3_finish', params)
        if int(answer.get('msg') or 0) != 1:
            log.error('job %s: finish refused: %s', params['nJobid'], answer.get('value'))
            if not params.get('cNewVer'):
                shutil.rmtree(job_dir, ignore_errors=True)
            return False
        if not keep:
            shutil.rmtree(job_dir, ignore_errors=True)
        return True

    def _stop_here(self, progress, job_dir):
        """At a stop: 'lost' writes nothing; 'cancelled' ends the job; any other reason puts it back in the queue."""
        reason = progress.stop_reason
        if reason == 'lost':
            shutil.rmtree(job_dir, ignore_errors=True)
            return 'lost'
        if reason == 'cancelled':
            progress.event('Stopped: the OCR run was cancelled.')
            self._finish(progress, job_dir, 'cancelled')
            return 'cancelled'
        progress.event(f'Paused after {progress.done} of {progress.to_ocr} pages ({reason}).')
        self._finish(progress, job_dir, 'requeue', keep=True)
        return 'requeue'

    def _read_and_save(self, job, progress, job_dir):
        key = job.get('cPath')
        if not key:
            raise JobError('The file has no storage path.')
        progress.step('downloading')
        if progress.stop_reason in FINAL_STOPS:
            return self._stop_here(progress, job_dir)

        state = _read_state(job_dir)
        if state.get('finish') and state.get('cPath') == key:      # saved before, the finish report did not arrive
            params = {**state['finish'], 'cWorker': self.settings.worker_id}
            progress.event('The searchable copy was saved before a restart; recording it.')
            progress.flush(force=True)
            return params['cResult'] if self._send_finish(params, job_dir) else 'lost'
        src = job_dir / 'source.pdf'
        if state.get('cPath') == key and state.get('seen') and src.exists():
            progress.event('Using the copy read before the pause.')
        else:
            shutil.rmtree(job_dir, ignore_errors=True)
            job_dir.mkdir(parents=True, exist_ok=True)
            source_version = job.get('cFVer') or self.storage.oldest_version(key)
            seen = self.storage.latest_version(key)
            if not source_version or not seen:
                raise JobError('The file is not in storage.')
            self.storage.download(key, source_version, src)
            state = {'cPath': key, 'source': source_version, 'seen': seen}
            _write_state(job_dir, state)

        pages = None
        if job.get('cPages') and str(job['cPages']).strip():
            try:
                pages = parse_page_range(job['cPages'], _page_count(src))
            except ValueError as error:
                raise JobError(f'Pages "{job["cPages"]}": {error}') from error
        engine, fallback = self.specs_for(job)
        out = job_dir / 'searchable.pdf'
        result = self._ocr(src, out, engine=engine, fallback=fallback, pages=pages, dpi=self.settings.dpi,
                           workers=self.settings.slots, work_dir=job_dir / 'pages',
                           on_event=progress.on_event, should_stop=progress.should_stop)

        if result.status == 'stopped':
            return self._stop_here(progress, job_dir)
        if result.status == 'nothing_to_do':
            why = _nothing_to_read(result, pages)
            progress.event(why)
            self._finish(progress, job_dir, 'skipped', error=why)
            return 'skipped'
        if result.status == 'failed':
            progress.event('No page could be read.', level='error')
            self._finish(progress, job_dir, 'failed', error='No page could be read.')
            return 'failed'

        progress.flush(force=True)
        if progress.stop_reason in FINAL_STOPS:      # a pause now lets the finished copy be saved
            return self._stop_here(progress, job_dir)
        progress.step('saving')
        try:
            new_version = self.storage.upload_new_version(key, result.output, expected_latest=state['seen'])
        except FileChanged as error:
            raise JobError(str(error)) from error
        failed = len(result.failed_pages)
        outcome = 'partial' if failed else 'done'
        error = f'{failed} page{"s" if failed != 1 else ""} could not be read.' if failed else None
        progress.event('Saved as a new version; the original is kept.')
        return outcome if self._finish(progress, job_dir, outcome, new_version=new_version, error=error) else 'lost'


def scrub_paths(text, root):
    """Takes the worker's own folders out of a message shown to users ('C:\\tmp\\ocr\\jobs\\1\\p00001.png' ->
    'p00001.png'): they say nothing to a user and tell an outsider how the server is laid out."""
    base = str(Path(root).resolve())
    for form in {base, base.replace('\\', '/'), str(root), str(root).replace('\\', '/')}:
        text = re.sub(re.escape(form) + r'[\\/][^\s\'"]*?([^\\/\s\'"]+)(?=[\s\'".,;:)]|$)', r'\1', text)
    return text


def _nothing_to_read(result, pages):
    if pages is not None:
        return 'The chosen pages already have text.'
    if any(result.skipped.get(i) == 'no text found' for i in range(result.page_count)):
        return 'No text was found on the scanned pages.'
    if any(k == 'blank' for k in result.kinds):
        return 'Every page already has text or is blank.'
    return 'Every page already has text.'


def _page_count(src):
    try:
        with fitz.open(str(src)) as doc:
            return doc.page_count
    except Exception as error:
        raise DocumentError('cannot open the PDF: the file is damaged or is not a PDF') from error


def _read_state(job_dir):
    try:
        return json.loads((Path(job_dir) / 'job.json').read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return {}


def _write_state(job_dir, state):
    Path(job_dir).mkdir(parents=True, exist_ok=True)
    tmp = Path(job_dir) / 'job.json.tmp'
    tmp.write_text(json.dumps(state), encoding='utf-8')
    os.replace(tmp, Path(job_dir) / 'job.json')


class Worker:
    def __init__(self, db, runner):
        self.db, self.runner = db, runner
        self.halt = threading.Event()

    def run_once(self):
        """Takes one job and runs it. False when there was none (nothing queued, or all OCR is paused)."""
        job = self.db.one('ocr3_claim', {'cWorker': self.runner.settings.worker_id})
        if int(job.get('msg') or 0) != 1:
            return False
        self.runner.run_job(job)
        return True

    def run_forever(self):
        s = self.runner.settings
        last_beat, errors = 0.0, 0
        last_work = time.monotonic()
        try:
            while not self.halt.is_set():
                try:
                    if self.run_once():
                        errors = 0
                        last_work = time.monotonic()
                        continue
                    errors = 0
                    if self.runner.has_pool() and time.monotonic() - last_work >= s.pool_idle_seconds:
                        self.runner.close_pool()      # nothing to read: the loaded models leave the shared server
                    if time.monotonic() - last_beat >= s.heartbeat_seconds:   # seen as alive while idle
                        self.db.one('ocr3_heartbeat', {'cWorker': s.worker_id, 'nSlots': s.slots, 'cVersion': VERSION,
                                                       'cHost': socket.gethostname()})
                        last_beat = time.monotonic()
                    self.halt.wait(s.idle_seconds)
                except Exception as error:
                    errors += 1
                    log.error('worker loop: %s (%s)', error.__class__.__name__, errors)
                    self.halt.wait(min(300, 5 * 2 ** min(errors, 6)))
        finally:
            self.runner.close_pool()

    def shutdown(self, *_):
        self.halt.set()
        self.runner.request_stop('shutdown')


def load_env_file(path):
    """KEY=VALUE lines; a key already set in the environment wins. Values are never printed."""
    for line in Path(path).read_text(encoding='utf-8').splitlines():
        line = line.strip()
        if not line or line.startswith('#') or '=' not in line:
            continue
        k, v = line.split('=', 1)
        os.environ.setdefault(k.strip(), v.strip().strip('"').strip("'"))


def main(argv=None):
    from ocr_db import db_from_env
    from ocr_storage import storage_from_env
    parser = argparse.ArgumentParser(description='eTabella OCR worker')
    parser.add_argument('--env-file')
    parser.add_argument('--once', action='store_true', help='take one job (if any) and stop')
    args = parser.parse_args(argv)
    logging.basicConfig(level=logging.INFO, format='%(asctime)s %(levelname)s %(message)s')
    if args.env_file:
        load_env_file(args.env_file)
    if hasattr(os, 'nice') and os.environ.get('OCR_NICE', '19') != '0':
        try:
            os.nice(int(os.environ.get('OCR_NICE', '19')))
        except OSError:
            pass
    settings = Settings.from_env()
    runner = JobRunner(db_from_env(), storage_from_env(), settings, hb_db=db_from_env())
    worker = Worker(runner.db, runner)
    signal.signal(signal.SIGTERM, worker.shutdown)
    signal.signal(signal.SIGINT, worker.shutdown)
    log.info('OCR worker %s started: %s slots, %s dpi', settings.worker_id, settings.slots, settings.dpi)
    if not settings.fixed_id:
        log.warning('OCR_WORKER_ID is not set: after a restart, the file this worker had in hand waits 5 minutes '
                    'before it is read again (set one fixed name per worker)')
    try:
        if args.once:
            worker.run_once()
        else:
            worker.run_forever()
    finally:
        runner.close_pool()
    log.info('OCR worker %s stopped', settings.worker_id)


if __name__ == '__main__':
    main()
