"""ocr_worker: one document from claim to finish, with page-by-page progress, pause/resume, cancel and failures.

FakeDb answers like the et_ocr3_* procedures; FakeStorage keeps versions in memory; FakeEngine writes a fixed layer.
"""
import json
import os
import sys
import threading
import time
import uuid
from pathlib import Path

import fitz
import pytest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import fixtures as fx  # noqa: E402
from ocr_storage import FileChanged, StorageError  # noqa: E402
import ocr_worker  # noqa: E402
from ocr_engine import EngineSpec  # noqa: E402
from ocr_worker import Heartbeat, JobError, JobRunner, Progress, Settings, Worker  # noqa: E402
from test_ocr_document import FakeEngine  # noqa: E402


class FakeDb:
    def __init__(self, jobs=(), stop_after_pages=None, stop_reason='paused', lost=False):
        self.jobs = list(jobs)
        self.calls = []
        self.stop_after_pages = stop_after_pages
        self.stop_reason = stop_reason
        self.lost = lost
        self.pages_done = 0
        self.lock = threading.Lock()

    def one(self, name, params):
        with self.lock:
            self.calls.append((name, json.loads(json.dumps(params, default=str))))
        if name == 'ocr3_claim':
            return self.jobs.pop(0) if self.jobs else {'msg': 0, 'value': 'nothing to do'}
        if name == 'ocr3_progress':
            if self.lost:
                return {'msg': -1, 'bStop': True, 'cStop': 'lost'}
            self.pages_done += sum(1 for p in params.get('jPages') or [] if p['cStatus'] == 'done')
            if self.stop_after_pages is not None and self.pages_done >= self.stop_after_pages:
                return {'msg': 1, 'bStop': True, 'cStop': self.stop_reason}
            return {'msg': 1, 'bStop': False, 'cStop': None}
        if name == 'ocr3_heartbeat':
            return {'msg': 1, 'bStop': False, 'cStop': None}
        if name == 'ocr3_finish':
            return {'msg': 1, 'value': 'OK'}
        raise AssertionError(name)

    def of(self, name):
        return [p for n, p in self.calls if n == name]


class FakeStorage:
    def __init__(self, data):
        self.versions = ['v1']
        self.data = {'v1': data}
        self.downloads, self.uploads = [], []
        self.fail_download = None
        self.change_before_upload = False

    def oldest_version(self, key):
        return self.versions[0]

    def latest_version(self, key):
        return self.versions[-1]

    def download(self, key, vid, dest):
        if self.fail_download:
            raise self.fail_download
        self.downloads.append(vid)
        Path(dest).parent.mkdir(parents=True, exist_ok=True)
        Path(dest).write_bytes(self.data[vid])

    def upload_new_version(self, key, path, expected_latest):
        if self.change_before_upload:
            raise FileChanged('the file changed while OCR was reading it (replaced or paginated); run OCR again')
        assert expected_latest == self.latest_version(key)
        vid = f'v{len(self.versions) + 1}'
        self.versions.append(vid)
        self.data[vid] = Path(path).read_bytes()
        self.uploads.append((key, vid))
        return vid


def job(**over):
    j = {'msg': 1, 'nJobid': str(uuid.uuid4()), 'nProcessid': str(uuid.uuid4()), 'nBundledetailid': str(uuid.uuid4()),
         'cFilename': 'Agreement.pdf', 'cPath': 'doc/case1/agreement.pdf', 'cFVer': 'v1', 'cLVer': 'v1',
         'cPages': None, 'cEngine': 'ppocr', 'cLanguages': 'eng', 'nPagesDone': 0}
    j.update(over)
    return j


@pytest.fixture
def sample(tmp_path):
    p = tmp_path / 'in.pdf'
    fx.sample_pdf(p)          # 1 text, 2 scan + stamp, 3 scan turned 270, 4 blank
    return p.read_bytes()


def runner(db, storage, tmp_path, engine=None, **settings):
    s = Settings(worker_id='w1', work_dir=tmp_path / 'work', slots=1, dpi=150, flush_seconds=0, heartbeat_seconds=60,
                 **settings)
    eng = engine or FakeEngine()
    return JobRunner(db, storage, s, specs_for=lambda j: (eng, None), hb_db=db), eng


def all_pages(db):
    pages = {}
    for p in db.of('ocr3_progress'):
        for row in p.get('jPages') or []:
            pages[row['nPage']] = row
    return pages


def test_a_document_is_read_page_by_page_and_saved_as_a_new_version(tmp_path, sample):
    db, st = FakeDb(), FakeStorage(sample)
    r, eng = runner(db, st, tmp_path)
    j = job()
    assert r.run_job(j) == 'done'

    assert st.downloads == ['v1'] and st.uploads == [('doc/case1/agreement.pdf', 'v2')]
    assert st.data['v2'].startswith(sample)                       # the original's bytes, then the text layers
    doc = fitz.open(stream=st.data['v2'], filetype='pdf')
    assert 'fake layer words' in doc[1].get_text() and 'fake layer words' in doc[2].get_text()

    fin = db.of('ocr3_finish')
    assert len(fin) == 1
    assert fin[0] == {'nJobid': j['nJobid'], 'cWorker': 'w1', 'cResult': 'done', 'cNewVer': 'v2', 'nPageCount': 4,
                      'nToOcr': 2, 'nPagesDone': 2, 'nPagesFailed': 0, 'nConf': 90.0, 'cError': None}

    prog = db.of('ocr3_progress')
    assert all(p['nJobid'] == j['nJobid'] and p['cWorker'] == 'w1' for p in prog)
    steps = [p['cStep'] for p in prog if p.get('cStep')]
    assert steps[0] == 'downloading' and 'reading pages' in steps and 'saving' in steps
    assert any(p.get('nPageCount') == 4 and p.get('nToOcr') == 2 for p in prog)
    assert any(p.get('cCurrent') == 'Agreement.pdf - page 3 of 4' and p.get('nCurrentPage') == 3 for p in prog)
    pages = all_pages(db)
    assert {k: v['cStatus'] for k, v in pages.items()} == {1: 'skipped', 2: 'done', 3: 'done', 4: 'skipped'}
    assert pages[1]['cKind'] == 'text' and pages[4]['cKind'] == 'blank' and pages[2]['cKind'] == 'scan'
    assert pages[2]['nConf'] == 90.0 and pages[2]['nWords'] == 3 and pages[2]['cEngine'] == 'fake'
    texts = [e['cText'] for p in prog for e in p.get('jEvents') or []]
    assert any(t.startswith('Page 2 read') for t in texts)
    assert not (tmp_path / 'work' / 'jobs' / j['nJobid']).exists()   # its own temporary files are gone


def test_without_a_known_original_the_oldest_stored_version_is_read(tmp_path, sample):
    db, st = FakeDb(), FakeStorage(sample)
    r, _ = runner(db, st, tmp_path)
    assert r.run_job(job(cFVer=None)) == 'done'
    assert st.downloads == ['v1']


def test_a_page_range_reads_only_those_pages(tmp_path, sample):
    db, st = FakeDb(), FakeStorage(sample)
    r, eng = runner(db, st, tmp_path)
    assert r.run_job(job(cPages='2')) == 'done'
    assert eng.calls == 1
    assert db.of('ocr3_finish')[0]['nToOcr'] == 1
    assert all_pages(db)[3]['cStatus'] == 'skipped'


def test_a_bad_page_range_fails_the_file_with_the_reason(tmp_path, sample):
    db, st = FakeDb(), FakeStorage(sample)
    r, _ = runner(db, st, tmp_path)
    assert r.run_job(job(cPages='9-12')) == 'failed'
    fin = db.of('ocr3_finish')[0]
    assert fin['cResult'] == 'failed' and 'page' in fin['cError'].lower()
    assert st.uploads == []


def test_a_document_that_already_has_text_is_skipped_and_nothing_is_saved(tmp_path):
    p = tmp_path / 'text.pdf'
    d = fitz.open()
    fx.text_page(d)
    fx.save(d, p)
    db, st = FakeDb(), FakeStorage(p.read_bytes())
    r, eng = runner(db, st, tmp_path)
    assert r.run_job(job()) == 'skipped'
    fin = db.of('ocr3_finish')[0]
    assert fin['cResult'] == 'skipped' and fin['cError'] == 'Every page already has text.'
    assert st.uploads == [] and eng.calls == 0


def test_pause_stops_between_pages_and_resume_reads_only_the_rest(tmp_path, sample):
    db, st = FakeDb(stop_after_pages=1, stop_reason='paused'), FakeStorage(sample)
    r, eng = runner(db, st, tmp_path)
    j = job()
    assert r.run_job(j) == 'requeue'
    assert db.of('ocr3_finish')[0]['cResult'] == 'requeue' and db.of('ocr3_finish')[0]['nPagesDone'] == 1
    assert st.uploads == [] and eng.calls == 1
    assert (tmp_path / 'work' / 'jobs' / j['nJobid']).exists()      # kept for the resume

    db2 = FakeDb()
    r2 = JobRunner(db2, st, r.settings, specs_for=lambda _j: (eng, None), hb_db=db2)
    assert r2.run_job(dict(j, nPagesDone=1)) == 'done'
    assert eng.calls == 2                                            # only the page not read before the pause
    assert st.downloads == ['v1']                                    # the source kept from before is reused
    fin = db2.of('ocr3_finish')[0]
    assert fin['cResult'] == 'done' and fin['nPagesDone'] == 2
    texts = [e['cText'] for p in db2.of('ocr3_progress') for e in p.get('jEvents') or []]
    assert any('already read before the pause' in t for t in texts)


@pytest.mark.parametrize('reason', ['paused all', 'shutdown'])
def test_pause_all_and_shutdown_also_put_the_file_back_in_the_queue(tmp_path, sample, reason):
    db, st = FakeDb(stop_after_pages=1, stop_reason=reason), FakeStorage(sample)
    r, _ = runner(db, st, tmp_path)
    assert r.run_job(job()) == 'requeue'


def test_cancel_stops_without_saving_and_tidies_up(tmp_path, sample):
    db, st = FakeDb(stop_after_pages=1, stop_reason='cancelled'), FakeStorage(sample)
    r, _ = runner(db, st, tmp_path)
    j = job()
    assert r.run_job(j) == 'cancelled'
    assert db.of('ocr3_finish')[0]['cResult'] == 'cancelled'
    assert st.uploads == []
    assert not (tmp_path / 'work' / 'jobs' / j['nJobid']).exists()


def test_a_job_taken_over_by_another_worker_is_dropped_without_writing_anything(tmp_path, sample):
    db, st = FakeDb(lost=True), FakeStorage(sample)
    r, _ = runner(db, st, tmp_path)
    j = job()
    assert r.run_job(j) == 'lost'
    assert db.of('ocr3_finish') == [] and st.uploads == []
    assert not (tmp_path / 'work' / 'jobs' / j['nJobid']).exists()


def test_a_file_changed_while_it_was_read_is_not_saved(tmp_path, sample):
    db, st = FakeDb(), FakeStorage(sample)
    st.change_before_upload = True
    r, _ = runner(db, st, tmp_path)
    assert r.run_job(job()) == 'failed'
    fin = db.of('ocr3_finish')[0]
    assert fin['cResult'] == 'failed' and 'changed while OCR was reading it' in fin['cError']


def test_some_pages_unreadable_is_partial_with_the_count(tmp_path, sample):
    db, st = FakeDb(), FakeStorage(sample)
    r, _ = runner(db, st, tmp_path, engine=FakeEngine(fail_calls={0}))
    assert r.run_job(job()) == 'partial'
    fin = db.of('ocr3_finish')[0]
    assert fin['cResult'] == 'partial' and fin['nPagesDone'] == 1 and fin['nPagesFailed'] == 1
    assert fin['cError'] == '1 page could not be read.'
    assert all_pages(db)[2]['cStatus'] == 'failed'
    assert len(st.uploads) == 1


def test_no_page_readable_fails_and_saves_nothing(tmp_path, sample):
    db, st = FakeDb(), FakeStorage(sample)
    r, _ = runner(db, st, tmp_path, engine=FakeEngine(fail_calls={0, 1}))
    assert r.run_job(job()) == 'failed'
    assert db.of('ocr3_finish')[0]['cError'] == 'No page could be read.'
    assert st.uploads == []


def test_a_damaged_pdf_fails_with_the_reason(tmp_path):
    db, st = FakeDb(), FakeStorage(b'this is not a pdf')
    r, _ = runner(db, st, tmp_path)
    assert r.run_job(job()) == 'failed'
    error = db.of('ocr3_finish')[0]['cError']
    assert 'cannot open the PDF' in error and 'damaged or is not a PDF' in error
    assert str(tmp_path) not in error and 'source.pdf' not in error      # no worker paths shown to users


def test_page_errors_shown_to_users_carry_no_worker_paths(tmp_path, sample):
    class PathEngine(FakeEngine):
        def ocr(self, image_path, dpi, out_pdf):
            raise RuntimeError(f'tesseract failed on {image_path} and {out_pdf}')
    db, st = FakeDb(), FakeStorage(sample)
    r, _ = runner(db, st, tmp_path, engine=PathEngine())
    assert r.run_job(job()) == 'failed'
    rows = [row for p in db.of('ocr3_progress') for row in p.get('jPages') or [] if row['cStatus'] == 'failed']
    texts = [e['cText'] for p in db.of('ocr3_progress') for e in p.get('jEvents') or []]
    assert len(rows) == 2 and all('tesseract failed on' in row['cError'] for row in rows)
    for text in [row['cError'] for row in rows] + texts:
        assert str(tmp_path) not in text and str(tmp_path).replace('\\', '/') not in text


def test_storage_errors_fail_the_file_with_the_reason(tmp_path, sample):
    db, st = FakeDb(), FakeStorage(sample)
    st.fail_download = StorageError('cannot read the file from storage: NoSuchVersion')
    r, _ = runner(db, st, tmp_path)
    assert r.run_job(job()) == 'failed'
    assert db.of('ocr3_finish')[0]['cError'] == 'cannot read the file from storage: NoSuchVersion'


def test_an_unexpected_error_fails_the_file_without_details_of_the_document(tmp_path, sample, monkeypatch):
    db, st = FakeDb(), FakeStorage(sample)
    r, _ = runner(db, st, tmp_path)
    monkeypatch.setattr(r, '_ocr', lambda *a, **k: (_ for _ in ()).throw(MemoryError()))
    assert r.run_job(job()) == 'failed'
    assert db.of('ocr3_finish')[0]['cError'] == 'OCR stopped with an error (MemoryError).'


def test_a_job_id_that_is_not_a_uuid_is_refused_before_any_file_is_touched(tmp_path, sample):
    db, st = FakeDb(), FakeStorage(sample)
    r, _ = runner(db, st, tmp_path)
    assert r.run_job(job(nJobid='../../etc')) == 'refused'
    assert st.downloads == [] and db.of('ocr3_finish') == []
    assert not (tmp_path / 'work').exists()


def test_heartbeat_passes_a_stop_request_on():
    class Db:
        def __init__(self):
            self.n = 0

        def one(self, name, params):
            self.n += 1
            return {'msg': 1, 'bStop': self.n >= 2, 'cStop': 'paused' if self.n >= 2 else None}
    got = []
    hb = Heartbeat(Db(), worker_id='w1', job_id='j1', every=0.01, on_stop=got.append, extra={'nSlots': 3})
    hb.start()
    deadline = time.time() + 2
    while not got and time.time() < deadline:
        time.sleep(0.01)
    hb.stop()
    assert got and got[0] == 'paused'


def test_worker_run_once_claims_with_its_id_and_runs_the_job(tmp_path, sample):
    j = job()
    db, st = FakeDb(jobs=[j]), FakeStorage(sample)
    r, _ = runner(db, st, tmp_path)
    w = Worker(db, r)
    assert w.run_once() is True
    assert db.of('ocr3_claim')[0] == {'cWorker': 'w1'}
    assert db.of('ocr3_finish')[0]['cResult'] == 'done'
    assert w.run_once() is False


def test_settings_from_env():
    s = Settings.from_env({'OCR_WORK_DIR': '/tmp/ocrw', 'OCR_SLOTS': '3', 'OCR_WORKER_ID': 'ocr-1', 'OCR_DPI': '200'})
    assert (s.worker_id, str(s.work_dir).replace('\\', '/'), s.slots, s.dpi) == ('ocr-1', '/tmp/ocrw', 3, 200)
    d = Settings.from_env({})
    assert d.slots == max(1, (os.cpu_count() or 2) - 1) and d.dpi == 300 and d.worker_id
    with pytest.raises(ValueError):
        Settings.from_env({'OCR_SLOTS': 'many'})


class RefusingFinishDb(FakeDb):
    """Answers finish like the database does for a job that is no longer this worker's."""

    def one(self, name, params):
        if name == 'ocr3_finish':
            with self.lock:
                self.calls.append((name, json.loads(json.dumps(params, default=str))))
            return {'msg': -1, 'value': 'This job is no longer yours.'}
        return super().one(name, params)


def test_a_copy_saved_before_a_crash_is_reported_again_under_this_worker(tmp_path, sample):
    db, st = FakeDb(), FakeStorage(sample)
    r, eng = runner(db, st, tmp_path)
    j = job()
    job_dir = tmp_path / 'work' / 'jobs' / j['nJobid']
    job_dir.mkdir(parents=True)
    saved = {'nJobid': j['nJobid'], 'cWorker': 'old-worker-1234', 'cResult': 'done', 'cNewVer': 'v2', 'nPageCount': 4,
             'nToOcr': 2, 'nPagesDone': 2, 'nPagesFailed': 0, 'nConf': 90.0, 'cError': None}
    (job_dir / 'job.json').write_text(json.dumps({'cPath': j['cPath'], 'seen': 'v1', 'finish': saved}), encoding='utf-8')
    assert r.run_job(j) == 'done'
    assert db.of('ocr3_finish') == [{**saved, 'cWorker': 'w1'}]
    assert st.downloads == [] and st.uploads == [] and eng.calls == 0
    assert not job_dir.exists()


def test_a_saved_copy_the_database_refused_keeps_its_note_for_the_next_try(tmp_path, sample):
    db, st = RefusingFinishDb(), FakeStorage(sample)
    r, _ = runner(db, st, tmp_path)
    j = job()
    assert r.run_job(j) == 'lost'
    assert st.uploads == [('doc/case1/agreement.pdf', 'v2')]
    state = json.loads((tmp_path / 'work' / 'jobs' / j['nJobid'] / 'job.json').read_text(encoding='utf-8'))
    assert state['finish']['cNewVer'] == 'v2'


def test_the_page_being_read_is_reported_when_it_starts_not_after_it_is_done():
    # e2e 2026-12-16 (17-ocr-live-ui): the stop check flushes just before a page starts, so a throttled report left
    # the previous page as "current" for the whole time the next one was read; the progress page then said "reading
    # page 5" while page 6 was being read, and no page of the strip was shown as being read.
    db = FakeDb()
    p = Progress(db, 'j1', 'w1', 'A.pdf', flush_seconds=60)
    p.on_event('document_start', {'kinds': ['scan', 'scan'], 'page_count': 2, 'to_ocr': 2})
    p.should_stop()
    p.on_event('page_start', {'page': 0})
    assert db.of('ocr3_progress')[-1].get('nCurrentPage') == 1
    p.on_event('page_done', {'page': 0, 'confidence': 90.0, 'words': 3, 'seconds': 1.0, 'engine': 'fake'})
    p.should_stop()
    p.on_event('page_start', {'page': 1})
    last = db.of('ocr3_progress')[-1]
    assert last.get('nCurrentPage') == 2 and last.get('cCurrent') == 'A.pdf - page 2 of 2'
    assert [x['nPage'] for x in last.get('jPages') or []] == [1]      # page 1's result goes with it, once


# ---- P1: the reading processes live as long as the worker; P2: restarts (2026-12-16) --------------------------------

class FakePool:
    made, closed = [], []

    def __init__(self, engine, fallback, workers):
        self.key = (engine, fallback, workers)
        self.broken = False
        FakePool.made.append(self)

    def matches(self, engine, fallback, workers):
        return self.key == (engine, fallback, workers)

    def close(self):
        FakePool.closed.append(self)


@pytest.fixture
def fake_pool(monkeypatch):
    FakePool.made, FakePool.closed = [], []
    monkeypatch.setattr(ocr_worker, 'PagePool', FakePool)
    return FakePool


def test_the_runner_keeps_one_pool_for_its_files_and_replaces_it_only_when_needed(tmp_path, fake_pool):
    r = JobRunner(FakeDb(), None, Settings(worker_id='w1', work_dir=tmp_path, slots=3))
    acc, quick = EngineSpec('ppocr'), EngineSpec('tesseract')
    p1 = r.pool_for(acc, quick)
    assert r.pool_for(acc, quick) is p1 and fake_pool.made == [p1]          # the next file: the same processes
    p2 = r.pool_for(quick, None)                                           # the Quick engine: other processes
    assert p2 is not p1 and fake_pool.closed == [p1] and p2.key == (quick, None, 3)
    p2.broken = True                                                        # a reading process died
    p3 = r.pool_for(quick, None)
    assert p3 is not p2 and fake_pool.closed == [p1, p2]
    assert r.has_pool()
    r.close_pool()
    assert fake_pool.closed[-1] is p3 and not r.has_pool()
    r.close_pool()                                                          # closing twice is harmless
    assert len(fake_pool.closed) == 3


def test_one_slot_reads_in_the_worker_process_without_a_pool(tmp_path, fake_pool):
    r = JobRunner(FakeDb(), None, Settings(worker_id='w1', work_dir=tmp_path, slots=1))
    assert r.pool_for(EngineSpec('ppocr'), None) is None and fake_pool.made == []


def test_each_file_gets_the_pool_and_a_broken_pool_is_dropped_with_a_clear_reason(tmp_path, fake_pool, monkeypatch):
    from concurrent.futures.process import BrokenProcessPool
    seen = []

    def fake_ocr_document(src, dst, **kw):
        seen.append(kw['pool'])
        if len(seen) == 2:
            raise BrokenProcessPool('a child process terminated abruptly')
        return 'read'

    monkeypatch.setattr(ocr_worker, 'ocr_document', fake_ocr_document)
    r = JobRunner(FakeDb(), None, Settings(worker_id='w1', work_dir=tmp_path, slots=2))
    kw = dict(engine=EngineSpec('ppocr'), fallback=EngineSpec('tesseract'), workers=2)
    assert r._ocr('a.pdf', 'b.pdf', **kw) == 'read'
    with pytest.raises(JobError, match='An OCR process stopped'):
        r._ocr('a.pdf', 'b.pdf', **kw)
    assert seen[0] is seen[1] and fake_pool.closed == [seen[0]] and not r.has_pool()


class _PoolRunner:
    """A runner stand-in: no jobs; counts how often its reading processes are let go."""

    def __init__(self, tmp_path, pool_idle):
        self.settings = Settings(worker_id='w1', work_dir=tmp_path, idle_seconds=0.01, heartbeat_seconds=60,
                                 pool_idle_seconds=pool_idle)
        self.pool, self.closed = object(), 0

    def has_pool(self):
        return self.pool is not None

    def close_pool(self):
        self.closed += 1
        self.pool = None

    def request_stop(self, reason='shutdown'):
        pass


def _run_worker_for(runner, seconds):
    w = Worker(FakeDb(), runner)
    t = threading.Thread(target=w.run_forever)
    t.start()
    time.sleep(seconds)
    w.shutdown()
    t.join(5)
    assert not t.is_alive()


def test_an_idle_worker_lets_its_reading_processes_go(tmp_path):
    # P1: on the shared server the loaded models are not kept while there is nothing to read
    r = _PoolRunner(tmp_path, pool_idle=0.05)
    _run_worker_for(r, 0.4)
    assert r.pool is None and r.closed >= 1


def test_a_stopping_worker_closes_its_reading_processes(tmp_path):
    r = _PoolRunner(tmp_path, pool_idle=1000)
    _run_worker_for(r, 0.1)
    assert r.closed == 1


def test_settings_read_the_pool_idle_time_and_whether_the_worker_id_is_fixed():
    # P2: a fixed OCR_WORKER_ID lets a restarted worker take back the file it had in hand at once
    s = Settings.from_env({'OCR_WORKER_ID': 'ocr-46-202', 'OCR_POOL_IDLE_SECONDS': '120'})
    assert s.worker_id == 'ocr-46-202' and s.fixed_id is True and s.pool_idle_seconds == 120
    d = Settings.from_env({})
    assert d.fixed_id is False and d.pool_idle_seconds == 300
    with pytest.raises(ValueError):
        Settings.from_env({'OCR_POOL_IDLE_SECONDS': '-1'})


def test_reading_processes_that_cannot_start_fail_the_file_with_a_clear_reason(tmp_path, monkeypatch):
    from concurrent.futures.process import BrokenProcessPool

    class CannotStart:
        def __init__(self, *a):
            raise BrokenProcessPool('a child process terminated abruptly')

    monkeypatch.setattr(ocr_worker, 'PagePool', CannotStart)
    r = JobRunner(FakeDb(), None, Settings(worker_id='w1', work_dir=tmp_path, slots=2))
    with pytest.raises(JobError, match='An OCR process stopped'):
        r._ocr('a.pdf', 'b.pdf', engine=EngineSpec('ppocr'), fallback=None, workers=2)
    assert not r.has_pool()


# Quick OCR on upload (owner yes 2026-12-17): the upload app starts its runs with cEngine 'tesseract' for Quick and
# 'ppocr' for Standard (et_ocr3_start keeps it on OcrJob; ocr3_claim hands it here). Characterization of the choice the
# worker already makes: no worker change ships with Quick.
def test_quick_tesseract_runs_are_read_with_tesseract_only_and_standard_with_ppocr_then_tesseract(tmp_path):
    specs_for = ocr_worker.default_specs(Settings(worker_id='w1', work_dir=tmp_path, model_dir='/models'))
    assert specs_for({'cEngine': 'tesseract', 'cLanguages': 'eng'}) == (EngineSpec('tesseract', ('eng',)), None)
    for job in ({'cEngine': 'ppocr', 'cLanguages': 'eng'}, {'cLanguages': 'eng'}, {'cEngine': None}, {'cEngine': ''}):
        assert specs_for(job) == (EngineSpec('ppocr', ('eng',), model_dir='/models'), EngineSpec('tesseract', ('eng',)))


def test_an_unknown_engine_name_is_never_taken_for_quick(tmp_path):
    specs_for = ocr_worker.default_specs(Settings(worker_id='w1', work_dir=tmp_path))
    for engine in ('Tesseract', 'tesseract ', 'quick', 'gpu'):
        engine_spec, fallback = specs_for({'cEngine': engine, 'cLanguages': 'eng'})
        assert engine_spec.kind == 'ppocr' and fallback == EngineSpec('tesseract', ('eng',))
