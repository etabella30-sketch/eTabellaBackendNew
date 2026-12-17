"""Integration run of the OCR worker on the ISOLATED test stack only (docker/isolated): real Postgres procedures
(migration 2026-12-16d on a schema-only copy, database etabella_ocr_it) and real MinIO with versioning (bucket
ocr-it), with PP-OCRv6 reading for real. Not collected by pytest (needs the stack). Prints ids and counts, never keys
or document text. Every run adds its own rows and objects; nothing is deleted.

    python tests/integration_iso.py --pg-port 5919 --s3 http://127.0.0.1:5909

Scenarios:
  A  four documents in one run: scanned (read, saved as a new version, original kept), text only (skipped), damaged
     (failed with the reason), numbered (read, then a one-file pagination task is built from its saved numbers)
  B  pause after 2 pages, check nothing was saved and the run shows paused, resume, check only the missing pages were
     read and the file was saved once
  C  cancel after the first page: nothing saved, run cancelled
  D  (P1) the reading processes of scenario A were made once for its files: each process built its engines once
  E  (P2) the real worker (its own process, fixed OCR_WORKER_ID) is killed hard after 2 pages; a worker with another
     name leaves the file alone; the same worker started again takes it back at once (not after 5 minutes), counted
     as lost once, keeps the pages read before the kill, and saves the file once
"""
import argparse
import io
import json
import os
import signal
import subprocess
import sys
import threading
import time
import uuid
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(HERE))

import boto3  # noqa: E402
import fitz  # noqa: E402
import psycopg2  # noqa: E402
from botocore.config import Config  # noqa: E402

import fixtures as fx  # noqa: E402
from ocr_db import OcrDb  # noqa: E402
from ocr_storage import OcrStorage  # noqa: E402
from ocr_worker import JobRunner, Settings, Worker  # noqa: E402

ISO = HERE.parents[3] / 'docker' / 'isolated'
BUCKET = 'ocr-it'
RESULTS = []


def check(name, ok, detail=''):
    RESULTS.append((name, bool(ok)))
    print(f'{"PASS" if ok else "FAIL"}  {name}{"  (" + str(detail) + ")" if detail else ""}')


def read_env(path):
    out = {}
    for line in Path(path).read_text(encoding='utf-8').splitlines():
        if '=' in line and not line.lstrip().startswith('#'):
            k, v = line.split('=', 1)
            out[k.strip()] = v.strip().strip('"').strip("'")
    return out


def pdf_bytes(build):
    d = fitz.open()
    build(d)
    buf = io.BytesIO()
    d.save(buf)
    d.close()
    return buf.getvalue()


def scans(n):
    def build(d):
        for i in range(n):
            fx.scan_page(d, lines=(f'Exhibit page {i + 1} of the bundle', f'Total due 12.{30 + i} on 0{1 + i % 9}/03/2025',
                                   'The parties agree to the terms set out below'))
    return build


def sample():
    tmp = Path(os.environ.get('TEMP', '/tmp')) / f'ocr-it-{uuid.uuid4().hex}.pdf'
    fx.sample_pdf(tmp)
    data = tmp.read_bytes()
    tmp.unlink()
    return data


def _child_inits():
    """Run inside a reading process: its id and how many times it built its engines."""
    import ocr_document
    return os.getpid(), ocr_document._POOL.get('inits')


WORKER_PROCESS = r'''
import sys
sys.path.insert(0, sys.argv[1])
import ocr_worker
ocr_worker.main([])
'''


def kill_tree(p):
    """A hard stop, like a crash or a lost server: nothing is finished or written."""
    if os.name == 'nt':
        subprocess.run(['taskkill', '/F', '/T', '/PID', str(p.pid)], capture_output=True)
    else:
        os.killpg(p.pid, signal.SIGKILL)
    p.wait(60)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--pg-port', type=int, default=5919)
    ap.add_argument('--s3', default='http://127.0.0.1:5909')
    ap.add_argument('--db', default='etabella_ocr_it')
    ap.add_argument('--slots', type=int, default=2)
    a = ap.parse_args()
    if a.db in ('etabella_tech_uuid', 'etabella'):
        sys.exit('refused: integration runs only on a throwaway database')
    env = {**read_env(ISO / 'compose.env.local')}
    dsn = dict(host='127.0.0.1', port=a.pg_port, dbname=a.db, user='postgres', password=env['ISO_PG_PASSWORD'])
    s3 = boto3.client('s3', endpoint_url=a.s3, aws_access_key_id=env['ISO_MINIO_USER'],
                      aws_secret_access_key=env['ISO_MINIO_PASS'], region_name='us-east-1',
                      config=Config(s3={'addressing_style': 'path'}))
    if BUCKET not in [b['Name'] for b in s3.list_buckets().get('Buckets', [])]:
        s3.create_bucket(Bucket=BUCKET)
    s3.put_bucket_versioning(Bucket=BUCKET, VersioningConfiguration={'Status': 'Enabled'})

    sql = psycopg2.connect(**dsn)
    sql.autocommit = True

    def q(text, *args):
        with sql.cursor() as c:
            c.execute(text, args)
            return c.fetchall() if c.description else None

    tx = psycopg2.connect(**dsn)        # a refcursor lives only inside its transaction

    def proc(name, params):
        with tx.cursor() as c:
            c.execute(f'SELECT public.et_{name}(%s::json, %s)', (json.dumps(params), 'itc'))
            c.execute('FETCH ALL IN "itc"')
            cols = [d[0] for d in c.description]
            rows = [dict(zip(cols, r)) for r in c.fetchall()]
        tx.commit()
        return rows

    tag = uuid.uuid4().hex[:8]
    case, section, user = str(uuid.uuid4()), str(uuid.uuid4()), str(uuid.uuid4())
    q('INSERT INTO "SectionMaster" ("nSectionid", "nCaseid", "cFolder") VALUES (%s, %s, %s)', section, case, f'ocr-it {tag}')
    q('INSERT INTO "UserMaster" ("nUserid", "isAdmin") VALUES (%s, false)', user)
    print(f'run {tag}: case {case}')

    def add_file(name, data, numbered=False):
        fid = str(uuid.uuid4())
        key = f'ocr-it/{tag}/{name}.pdf'
        v1 = s3.put_object(Bucket=BUCKET, Key=key, Body=data, ContentType='application/pdf')['VersionId']
        q('INSERT INTO "BundleDetail" ("nBundledetailid", "nSectionid", "cFilename", "cPath", "cTab", "cRefpage") '
          'VALUES (%s, %s, %s, %s, %s, %s)', fid, section, f'{name}.pdf', key, f'T{name[:3]}' if numbered else None,
          '12-15' if numbered else None)
        q('INSERT INTO "BDAttributes" ("nBundledetailid", "cFVer", "cLVer", "jPagination") VALUES (%s, %s, %s, %s)',
          fid, v1, v1, json.dumps({'label': 'both', 'position': 'bottom-right'}) if numbered else None)
        return {'id': fid, 'key': key, 'v1': v1, 'data': data}

    def new_run(files, engine='ppocr'):
        rid = str(uuid.uuid4())
        q('INSERT INTO "ProcessRun" ("nProcessid", "cKind", "nCaseid", "nUserid", "cScope", "bCancellable") '
          'VALUES (%s, %s, %s, %s, %s, true)', rid, 'ocr', case, user, f'ocr-it {tag}')
        ans = proc('ocr3_enqueue', {'nProcessid': rid, 'cEngine': engine, 'jFiles': [{'nBundledetailid': f['id']} for f in files]})
        check('enqueue accepted every file', ans[0]['msg'] == 1 and ans[0]['nQueued'] == len(files), ans[0])
        return rid

    def versions(key):
        vs = [v for v in s3.list_object_versions(Bucket=BUCKET, Prefix=key).get('Versions', []) if v['Key'] == key]
        return sorted(vs, key=lambda v: v['LastModified'])

    def body(key, vid):
        return s3.get_object(Bucket=BUCKET, Key=key, VersionId=vid)['Body'].read()

    work = Path(os.environ.get('TEMP', '/tmp')) / f'ocr-it-work-{tag}'

    def make_worker(slots):
        st = Settings(worker_id=f'it-{tag}-{slots}', work_dir=work, slots=slots, dpi=200, flush_seconds=0.5,
                      heartbeat_seconds=5)
        db = OcrDb(lambda: psycopg2.connect(**dsn), (psycopg2.OperationalError, psycopg2.InterfaceError))
        hb = OcrDb(lambda: psycopg2.connect(**dsn), (psycopg2.OperationalError, psycopg2.InterfaceError))
        return Worker(db, JobRunner(db, OcrStorage(s3, BUCKET), st, hb_db=hb))

    # ---- A: four documents ------------------------------------------------------------------------------------------
    f_scan = add_file('scanned', sample())
    f_text = add_file('textonly', pdf_bytes(lambda d: fx.text_page(d)))
    f_bad = add_file('damaged', b'%PDF-1.7\nthis file is broken\n')
    f_num = add_file('numbered', pdf_bytes(scans(2)), numbered=True)
    run_a = new_run([f_scan, f_text, f_bad, f_num])
    w = make_worker(a.slots)
    t0 = time.monotonic()
    while w.run_once():          # older runs left queued in this throwaway database are taken too (oldest first)
        pass
    left = q('SELECT count(*) FROM "OcrJob" WHERE "nProcessid" = %s AND "cStatus" IN (%s, %s)', run_a, 'queued', 'running')[0][0]
    check('A: worker finished the 4 files', left == 0, f'{time.monotonic() - t0:.1f} s, {a.slots} slots')
    jobs = {r[0]: r[1:] for r in q('SELECT "nBundledetailid"::text, "cStatus", "nPagesDone", "nToOcr", "nPageCount", '
                                   '"cNewVer", "cError", "cRepaginate" FROM "OcrJob" WHERE "nProcessid" = %s', run_a)}
    s, t, b, n = jobs[f_scan['id']], jobs[f_text['id']], jobs[f_bad['id']], jobs[f_num['id']]
    check('A: scanned file done, 2 of 4 pages read', s[0] == 'done' and s[1] == 2 and s[2] == 2 and s[3] == 4, s[:4])
    vs = versions(f_scan['key'])
    check('A: scanned file has 2 versions, the new one recorded', len(vs) == 2 and vs[-1]['VersionId'] == s[4], len(vs))
    check('A: original version unchanged', body(f_scan['key'], f_scan['v1']) == f_scan['data'])
    new = body(f_scan['key'], s[4])
    check('A: searchable copy starts with the original bytes', new.startswith(f_scan['data']))
    doc = fitz.open(stream=new, filetype='pdf')
    words = len(doc[1].get_text('words')) + len(doc[2].get_text('words'))
    check('A: scanned pages now have searchable words', words >= 10, f'{words} words on pages 2-3')
    attrs = q('SELECT "cFVer", "cLVer", "cOcrVer", "nEStatus" FROM "BDAttributes" WHERE "nBundledetailid" = %s', f_scan['id'])[0]
    check('A: BDAttributes original kept, OCR copy shown, search re-index asked',
          attrs[0] == f_scan['v1'] and attrs[1] == s[4] and attrs[2] == s[4] and attrs[3] is None, attrs)
    check('A: text-only file skipped, nothing saved', t[0] == 'skipped' and len(versions(f_text['key'])) == 1, t[0])
    check('A: damaged file failed with the reason', b[0] == 'failed' and b[5] == 'cannot open the PDF: the file is damaged or is not a PDF', b[5])
    check('A: damaged file not changed', len(versions(f_bad['key'])) == 1)
    check('A: numbered file done and waiting for pagination', n[0] == 'done' and n[6] == 'pending', (n[0], n[6]))
    pages = q('SELECT p."nPage", p."cKind", p."cStatus" FROM "OcrPage" p JOIN "OcrJob" j USING ("nJobid") '
              'WHERE j."nBundledetailid" = %s ORDER BY 1', f_scan['id'])
    check('A: one row per page with its kind', [tuple(p) for p in pages] ==
          [(1, 'text', 'skipped'), (2, 'scan', 'done'), (3, 'scan', 'done'), (4, 'blank', 'skipped')], pages)
    ev = q('SELECT count(*) FROM "OcrEvent" WHERE "nProcessid" = %s', run_a)[0][0]
    check('A: live log lines written', ev >= 8, ev)
    run = q('SELECT "cStatus", "nTotal", "nDone", "nFailed", "nSkipped", "jSummary" FROM "ProcessRun" WHERE "nProcessid" = %s', run_a)[0]
    check('A: run closed as partial with counts', run[0] == 'partial' and run[1:5] == (4, 2, 1, 1), run[:5])
    for _ in range(20):              # files of older runs in this throwaway database come first (oldest first)
        rp = proc('ocr3_repaginate_next', {})
        if not rp or rp[0]['msg'] != 1 or str(rp[0]['nBundledetailid']) == f_num['id']:
            break
        proc('ocr3_repaginate_done', {'nJobid': str(rp[0]['nJobid']), 'cResult': 'done'})
    check('A: pagination task built for the numbered file', rp and rp[0]['msg'] == 1 and str(rp[0]['nBundledetailid']) == f_num['id'],
          rp[0].get('value') if rp else None)
    if rp and rp[0]['msg'] == 1:
        jd = rp[0]['jsonData']
        jd = json.loads(jd) if isinstance(jd, str) else jd
        check('A: task carries the saved numbers and style', jd[0]['cRefpage'] == '12-15' and jd[0]['jPagination'].get('label') == 'both', jd[0]['cRefpage'])
        proc('ocr3_repaginate_done', {'nJobid': str(rp[0]['nJobid']), 'cResult': 'done'})

    # ---- D: one set of reading processes for every file of scenario A (P1) -------------------------------------------
    if a.slots > 1:
        pool = w.runner._pool
        stats = {pool.submit(_child_inits).result() for _ in range(4 * a.slots)} if pool is not None else set()
        check('D: the reading processes were kept after the files', pool is not None and not pool.broken)
        check('D: each reading process built its engines once for all files',
              bool(stats) and {n for _, n in stats} == {1} and len({pid for pid, _ in stats}) <= a.slots, sorted(stats))
        w.runner.close_pool()
        check('D: closing lets them go', not w.runner.has_pool())

    # ---- B: pause and resume ----------------------------------------------------------------------------------------
    f_long = add_file('long', pdf_bytes(scans(6)))
    run_b = new_run([f_long])
    w1 = make_worker(1)
    out = {}
    th = threading.Thread(target=lambda: out.setdefault('took', w1.run_once()))
    th.start()
    deadline = time.monotonic() + 300
    while time.monotonic() < deadline:
        done = q('SELECT count(*) FROM "OcrPage" p JOIN "OcrJob" j USING ("nJobid") WHERE j."nProcessid" = %s AND p."cStatus" = %s', run_b, 'done')[0][0]
        if done >= 2:
            break
        time.sleep(0.2)
    ans = proc('ocr3_control', {'nProcessid': run_b, 'cAction': 'pause', 'nMasterid': user})
    check('B: pause accepted', ans[0]['msg'] == 1, ans[0].get('value'))
    th.join(300)
    job = q('SELECT "cStatus", "nPagesDone", "nToOcr" FROM "OcrJob" WHERE "nProcessid" = %s', run_b)[0]
    run = q('SELECT "cStatus" FROM "ProcessRun" WHERE "nProcessid" = %s', run_b)[0][0]
    check('B: stopped between pages and queued again', job[0] == 'queued' and 2 <= job[1] < job[2], job)
    check('B: run shows paused', run == 'paused', run)
    check('B: nothing saved while paused', len(versions(f_long['key'])) == 1)
    check('B: a paused run is not handed out', not w1.run_once())
    ans = proc('ocr3_control', {'nProcessid': run_b, 'cAction': 'resume', 'nMasterid': user})
    check('B: resume accepted', ans[0]['msg'] == 1, ans[0].get('value'))
    check('B: worker took the file again', w1.run_once())
    job = q('SELECT "cStatus", "nPagesDone", "cNewVer" FROM "OcrJob" WHERE "nProcessid" = %s', run_b)[0]
    reads = q('SELECT count(*) FROM "OcrEvent" WHERE "nProcessid" = %s AND "cText" LIKE %s', run_b, 'Page % read:%')[0][0]
    again = q('SELECT count(*) FROM "OcrEvent" WHERE "nProcessid" = %s AND "cText" LIKE %s', run_b, '%before the pause%')[0][0]
    check('B: finished with all 6 pages', job[0] == 'done' and job[1] == 6, job[:2])
    check('B: each page read once (resume read only the rest)', reads == 6 and again >= 2, f'{reads} reads, {again} kept')
    check('B: saved once', len(versions(f_long['key'])) == 2)
    check('B: run done', q('SELECT "cStatus" FROM "ProcessRun" WHERE "nProcessid" = %s', run_b)[0][0] == 'done')

    # ---- C: cancel -------------------------------------------------------------------------------------------------
    f_cut = add_file('cancelled', pdf_bytes(scans(5)))
    run_c = new_run([f_cut])
    w2 = make_worker(1)
    th = threading.Thread(target=w2.run_once)
    th.start()
    deadline = time.monotonic() + 300
    while time.monotonic() < deadline:
        if q('SELECT count(*) FROM "OcrPage" p JOIN "OcrJob" j USING ("nJobid") WHERE j."nProcessid" = %s AND p."cStatus" = %s', run_c, 'done')[0][0] >= 1:
            break
        time.sleep(0.2)
    proc('ocr3_control', {'nProcessid': run_c, 'cAction': 'cancel', 'nMasterid': user})
    th.join(300)
    job = q('SELECT "cStatus" FROM "OcrJob" WHERE "nProcessid" = %s', run_c)[0][0]
    run = q('SELECT "cStatus" FROM "ProcessRun" WHERE "nProcessid" = %s', run_c)[0][0]
    check('C: cancelled between pages, nothing saved', job == 'cancelled' and len(versions(f_cut['key'])) == 1, job)
    check('C: run cancelled', run == 'cancelled', run)
    check('C: no work folders left', not any((work / 'jobs').glob('*')) if (work / 'jobs').exists() else True)

    # ---- E: the worker is killed and started again under its fixed name (P2) -------------------------------------
    f_kill = add_file('killed', pdf_bytes(scans(6)))
    run_e = new_run([f_kill])
    wid = f'it-{tag}-restart'
    child_env = {**os.environ,
                 'OCR_DB_DSN': f"host=127.0.0.1 port={a.pg_port} dbname={a.db} user=postgres password={env['ISO_PG_PASSWORD']}",
                 'DO_SPACES_ENDPOINT': a.s3, 'DO_SPACES_KEY': env['ISO_MINIO_USER'], 'DO_SPACES_SECRET': env['ISO_MINIO_PASS'],
                 'DO_SPACES_BUCKET_NAME': BUCKET, 'DO_S3': 'MINIO', 'DO_SPACES_REGION': 'us-east-1',
                 'OCR_WORKER_ID': wid, 'OCR_SLOTS': '2', 'OCR_DPI': '200', 'OCR_IDLE_SECONDS': '1',
                 'OCR_FLUSH_SECONDS': '0.5', 'OCR_HEARTBEAT_SECONDS': '5', 'OCR_NICE': '0',
                 'OCR_WORK_DIR': str(work / 'restart')}

    def start_worker():
        kw = {'start_new_session': True} if os.name != 'nt' else {}
        return subprocess.Popen([sys.executable, '-c', WORKER_PROCESS, str(HERE.parent)], env=child_env,
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, **kw)

    def job_e():
        return q('SELECT "nJobid", "cStatus", "cWorker", "nLost", "nPagesDone", "dStartDt", "cNewVer" FROM "OcrJob" '
                 'WHERE "nProcessid" = %s', run_e)[0]

    first = start_worker()
    deadline = time.monotonic() + 600
    while time.monotonic() < deadline and job_e()[4] < 2:
        time.sleep(0.3)
    kill_tree(first)
    before = job_e()
    check('E: killed after 2+ pages, the file still marked as being read by that worker',
          before[1] == 'running' and before[2] == wid and 2 <= before[4] < 6, before[1:5])
    other = OcrDb(lambda: psycopg2.connect(**dsn), (psycopg2.OperationalError, psycopg2.InterfaceError))
    claim = other.one('ocr3_claim', {'cWorker': f'it-{tag}-other'})
    other.close()
    check('E: a worker with another name leaves the file alone (heartbeat still fresh)',
          (claim or {}).get('msg') == 0 and job_e()[2] == wid, (claim or {}).get('value'))
    t_restart = time.monotonic()
    second = start_worker()
    taken = None
    while time.monotonic() < t_restart + 120:
        j = job_e()
        if j[3] == 1:
            taken = time.monotonic() - t_restart
            break
        time.sleep(0.3)
    check('E: the same worker started again takes its file back at once, counted as lost once',
          taken is not None and taken < 60, f'{taken:.1f} s' if taken is not None else 'not taken in 120 s')
    deadline = time.monotonic() + 600
    while time.monotonic() < deadline and job_e()[1] in ('queued', 'running'):
        time.sleep(0.5)
    kill_tree(second)
    after = job_e()
    kept = q('SELECT count(*) FROM "OcrEvent" WHERE "nProcessid" = %s AND "cText" LIKE %s', run_e, '%before the pause%')[0][0]
    check('E: finished with all 6 pages', after[1] == 'done' and after[4] == 6, after[1:5])
    check('E: pages read before the kill were kept, not read again', kept >= 2, f'{kept} kept')
    check('E: saved once, original kept', len(versions(f_kill['key'])) == 2
          and body(f_kill['key'], f_kill['v1']) == f_kill['data'])

    sql.close()
    tx.close()
    failed = [n for n, ok in RESULTS if not ok]
    print(f'\n{len(RESULTS) - len(failed)}/{len(RESULTS)} checks passed')
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
