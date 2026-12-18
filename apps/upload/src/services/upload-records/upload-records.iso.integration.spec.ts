/**
 * Upload records 2026-12-17: integration against the REAL procedures of migrations 17a / 17b / 17d on the ISOLATED test
 * database only (Docker container iso-postgres, database etabella). Opt-in: runs only with UPLOAD_RECORDS_ISO=1.
 *
 * The services build their calls exactly as in production (real QueryBuilderService); the SQL is captured and run in ONE
 * psql session that starts with BEGIN and ends with ROLLBACK, so no row stays. The fixture (a batch with its upload files
 * and a ZIP job) is created inside that transaction. Row counts of every table touched are compared before and after.
 */
import { execFileSync } from 'child_process';
import { QueryBuilderService } from '@app/global/db/pg/query-builder.service';
import { UploadRecordsService } from './upload-records.service';
import { OPEN_FILES_SQL, UNPACKING_ZIPS_SQL } from './upload-cancel.service';

const RUN = process.env.UPLOAD_RECORDS_ISO === '1';
const CONTAINER = 'iso-postgres';
const DATABASE = 'etabella';

// Read from iso (read-only): a case, an active member of it, two documents of it.
const CASE = '6c3da821-9d87-4d9b-95c3-1c6e870d07fb';
const USER = '7c987b4c-8228-4254-b6ed-d265be6ffa23';
const DOC1 = '2ede7a37-b652-40a9-8b1b-1023248e06df';
const DOC2 = '10481d56-0ea7-4556-bba6-bc0345cd84ba';
// Created inside the transaction (rolled back).
const UP = 'f17e0000-0000-4000-8000-000000000001';
const UD_F1 = 'f17e0000-0000-4000-8000-000000000011';
const UD_F2 = 'f17e0000-0000-4000-8000-000000000012';
const UD_ZIP = 'f17e0000-0000-4000-8000-000000000013';
const UD_DOC = 'f17e0000-0000-4000-8000-000000000014';
const JOB = 'f17e0000-0000-4000-8000-000000000021';
const SHA1 = 'a'.repeat(64);
const SHA2 = 'b'.repeat(64);
const TABLES = ['UploadAudit', 'UploadStoredFile', 'UploadLoadFile', 'UploadLoadFileRow', 'UploadLoadFileApply', 'UploadMaster', 'UploadDetail', 'JobMaster'];

function psql(sql: string): string {
  if (!/^\s*BEGIN;/.test(sql) && !/^\s*SELECT/i.test(sql)) throw new Error('refused: a writing script must start with BEGIN');
  if (/^\s*BEGIN;/.test(sql) && !/ROLLBACK;\s*$/.test(sql)) throw new Error('refused: a writing script must end with ROLLBACK');
  return execFileSync('docker', ['exec', '-i', CONTAINER, 'psql', '-U', 'postgres', '-d', DATABASE, '-v', 'ON_ERROR_STOP=1', '-q', '-At', '-F', '|'],
    { input: sql, encoding: 'utf8', timeout: 60000 });
}

const counts = () => psql(`SELECT ${TABLES.map((t) => `(SELECT count(*) FROM "${t}")`).join(', ')};`).trim();
const lit = (v: unknown) => (v === null || v === undefined ? 'NULL' : `'${String(Array.isArray(v) ? `{${v.join(',')}}` : v).replace(/'/g, "''")}'`);

/** A DbService that captures what the services would send and answers "accepted". */
function capturingDb() {
  const qb = new QueryBuilderService();
  jest.spyOn(qb, 'print_query').mockImplementation(() => undefined);
  const steps: string[] = [];
  let n = 0;
  return {
    steps,
    db: {
      executeRef: jest.fn(async (fun: string, params: any) => {
        const name = `call ${++n} ${fun}`;
        const sql = qb.buildQuery({ ...params }, fun, 1).replace(/;fetch all in "r1";$/, '; fetch all in "r1"; close "r1";');
        steps.push(`\\echo === ${name}\n${sql}`);
        return { success: true, data: [[{ msg: 1, nMarked: 0, nSaved: 0, nAlready: 0, nOther: 0 }]] };
      }),
      rowQuery: jest.fn(async (sql: string, params: unknown[]) => {
        const name = `query ${++n}`;
        steps.push(`\\echo === ${name}\nPREPARE q${n} AS ${sql};\nEXECUTE q${n}(${params.map(lit).join(', ')});\nDEALLOCATE q${n};`);
        return { success: true, data: [] };
      }),
    },
  };
}

(RUN ? describe : describe.skip)('upload records against the real procedures (iso, rolled back)', () => {
  it('every call the upload app makes is accepted by the procedures, and no row stays', async () => {
    const before = counts();
    const { db, steps } = capturingDb();
    const store = new Map<string, string>();
    const redis = { setValue: async (k: string, v: string) => { store.set(k, v); }, getValue: async (k: string) => store.get(k) ?? null };
    const logs = { info: jest.fn(), warn: jest.fn(), error: jest.fn() };
    const records = new UploadRecordsService({ get: (k: string) => (k === 'UPLOAD_RECORDS_ENABLED' ? 'true' : undefined) } as any, db as any, redis as any, logs as any);
    const ref = { nCaseid: CASE, nUPid: UP };
    const person = { nMasterid: USER, cSource: 'upload-page' as const };
    const app = { nMasterid: USER, cSource: 'upload-app' as const };

    // 17a: the audit rows the upload app writes (shapes pinned by the unit specs of each hook).
    await records.audit(ref, [{ cAction: 'uploaded', jDetails: { step: 'batch_started', nTotal: 4 } }], person);
    await records.audit(ref, [{ cAction: 'uploaded', nUDid: UD_F1, jDetails: { step: 'received', cName: 'a.pdf', nBytes: 10, nParts: 1 } }], person);
    await records.audit(ref, [{ cAction: 'uploaded', nUDid: UD_DOC, nBundledetailid: DOC1, jDetails: { step: 'saved', cPath: `doc/case${CASE}/x.PDF`, cName: 'x.pdf', cStatus: 'C' } }], app);
    await records.audit(ref, [{ cAction: 'replaced', nUDid: UD_DOC, nBundledetailid: DOC1, jDetails: { step: 'saved', cOldPath: `doc/case${CASE}/old.PDF`, cNewPath: `doc/case${CASE}/x.PDF` } }], app);
    await records.audit(ref, [{ cAction: 'failed', nUDid: UD_F2, nBundledetailid: null, jDetails: { step: 'save', cReason: 'Folder not found' } }], app);
    await records.audit(ref, [
      { cAction: 'uploaded', nUDid: UD_ZIP, nBundledetailid: DOC2, jDetails: { step: 'saved', cPath: `doc/case${CASE}/e.pdf`, cEntryPath: 'dir/e.pdf' } },
      { cAction: 'skipped', nUDid: UD_ZIP, jDetails: { step: 'zip_entry', cEntryPath: '../x.pdf', code: 'UNSAFE_PATH', cReason: 'unsafe' } },
      { cAction: 'failed', nUDid: UD_ZIP, jDetails: { step: 'zip_entry', cEntryPath: 'bad.txt', code: 'CORRUPTED', cReason: 'bad' } },
      { cAction: 'uploaded', nUDid: UD_ZIP, jDetails: { step: 'unpacked', nJobid: JOB, nTotal: 3, nSaved: 1, nFailed: 2, nRefused: 1 } },
      { cAction: 'cancelled', nUDid: UD_ZIP, jDetails: { step: 'unpack_stopped', code: 'UPLOAD_CANCELLED', cReason: 'stopped' } },
    ], app);
    await records.audit(ref, [{ cAction: 'cancelled', nUDid: UD_ZIP, jDetails: { step: 'unpacking', nJobid: JOB, cReason: null } }], person);
    await records.audit(ref, [{ cAction: 'checksum_mismatch', nUDid: UD_DOC, nBundledetailid: DOC1, jDetails: { cPath: 'doc/x', nBytes: 1, cSha256: SHA1 } }], { cSource: 'upload-app' });
    // 17b: stored files of every role, then the same again (already recorded, identical), then a different checksum.
    const files = [
      { nUDid: UD_DOC, nBundledetailid: DOC1, cRole: 'document' as const, cPath: `doc/case${CASE}/f17e-doc.PDF`, nBytes: 12, cSha256: SHA1 },
      { nUDid: UD_ZIP, cRole: 'zip' as const, cPath: `doc/case${CASE}/f17e.zip`, nBytes: 2, cSha256: SHA2 },
      { nUDid: UD_ZIP, nBundledetailid: DOC2, cRole: 'zipentry' as const, cPath: `doc/case${CASE}/f17e-e.txt`, nBytes: 5, cSha256: SHA1 },
      { nUDid: UD_ZIP, nBundledetailid: DOC2, cRole: 'converted' as const, cPath: `doc/case${CASE}/f17e-e.pdf`, nBytes: 7, cSha256: SHA2 },
    ];
    await records.stored(ref, files);
    await records.stored(ref, files);
    await records.stored(ref, [{ ...files[0], cSha256: SHA2 }]);
    // 17d: cancel two open files (a person, the starter), then expiry by the cleaner of one already cancelled.
    await records.markEnded({ cEnd: 'cancelled', nCaseid: CASE, nUPid: UP, nMasterid: USER, cSource: 'upload-page', cReason: 'Wrong folder', jUDids: [UD_F1, UD_F2, UD_DOC] });
    await records.markEnded({ cEnd: 'expired', nCaseid: CASE, nUPid: UP, nMasterid: null, cSource: 'cleaner', cReason: 'No part arrived for the retention period; the temporary parts were removed.', jUDids: [UD_F1] });
    // the reads (parameterised SQL) of the services
    await records.endedStatus(UD_F1);
    await records.unpackCancelled(UD_ZIP);
    await records.caseOfBatch(UP);
    await db.rowQuery(OPEN_FILES_SQL, [UP]);
    await db.rowQuery(UNPACKING_ZIPS_SQL, [UP, null]);
    await db.rowQuery(UNPACKING_ZIPS_SQL, [UP, [UD_ZIP]]);

    const fixture = `
INSERT INTO "UploadMaster" ("nUPid", "nCaseid", "nUserid", "nTotal") VALUES ('${UP}', '${CASE}', '${USER}', 4);
INSERT INTO "UploadDetail" ("nUDid", "nUPid", "cName", "cType", "cStatus") VALUES
  ('${UD_F1}', '${UP}', 'a.pdf', 'PDF', 'F'), ('${UD_F2}', '${UP}', 'b.pdf', 'PDF', 'F'),
  ('${UD_ZIP}', '${UP}', 'z.zip', 'ZIP', 'C'), ('${UD_DOC}', '${UP}', 'x.pdf', 'PDF', 'C');
INSERT INTO "JobMaster" ("nJobid", "nUDid", "nCaseid", "nUserid", "cPath", "cStatus") VALUES ('${JOB}', '${UD_ZIP}', '${CASE}', '${USER}', 'doc/case${CASE}/f17e.zip', 'P');`;
    const script = `BEGIN;\n${fixture}\n${steps.join('\n')}\n\\echo === after\nSELECT "cAction", count(*) FROM "UploadAudit" WHERE "nUPid" = '${UP}' GROUP BY 1 ORDER BY 1;\nSELECT "cRole", count(*) FROM "UploadStoredFile" WHERE "nUPid" = '${UP}' GROUP BY 1 ORDER BY 1;\nSELECT "nUDid", "cStatus" FROM "UploadDetail" WHERE "nUPid" = '${UP}' ORDER BY 1;\nROLLBACK;\n`;
    const out = psql(script);
    const sections = Object.fromEntries(out.split(/^=== /m).filter(Boolean).map((part) => {
      const [title, ...rows] = part.trim().split('\n');
      return [title.trim(), rows.filter((r) => r && r !== 'PREPARE' && r !== 'DEALLOCATE')];
    }));
    // Every procedure call answered msg 1, except the stored file sent with another checksum (refused, by design).
    const calls = Object.entries(sections).filter(([k]) => k.startsWith('call '));
    const answers = calls.map(([k, rows]) => [k, rows.find((r) => /^-?1\|/.test(r)) ?? rows.join(' ')]);
    const refused = answers.filter(([, row]) => !String(row).startsWith('1|'));
    expect(refused.map(([k]) => k)).toEqual(['call 11 upload_stored_add']);
    expect(String(refused[0][1])).toMatch(/different checksum/);
    // stored: 4 added, then 4 already recorded
    expect(answers.find(([k]) => k === 'call 9 upload_stored_add')?.[1]).toMatch(/^1\|/);
    // reads
    expect(sections['query 14']).toEqual(['X']); // UD_F1: cancelled, then left as it is by the expiry (already ended)
    expect(sections['query 15']).toEqual(['t']); // the ZIP's unpacking was cancelled
    expect(sections['query 16']).toEqual([CASE]);
    expect(sections['query 17']).toEqual([]); // no 'F' file left in the batch
    expect(sections['query 18']).toEqual([`${UD_ZIP}|${JOB}`]);
    expect(sections['query 19']).toEqual([`${UD_ZIP}|${JOB}`]);
    expect(sections.after).toEqual(expect.arrayContaining([
      `${UD_F1}|X`, `${UD_F2}|X`, `${UD_ZIP}|C`, `${UD_DOC}|C`, 'zip|1', 'zipentry|1', 'document|1', 'converted|1',
    ]));
    // nothing stays
    expect(counts()).toBe(before);
    // eslint-disable-next-line no-console
    console.log(`iso counts before = after: ${before} (${TABLES.join(', ')})\n${answers.map(([k, r]) => `${k}: ${r}`).join('\n')}`);
  }, 120000);
});
