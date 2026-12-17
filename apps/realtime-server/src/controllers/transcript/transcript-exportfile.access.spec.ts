import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as fs from 'fs';
import * as jwt from 'jsonwebtoken';
import * as os from 'os';
import * as path from 'path';
import * as request from 'supertest';
import { CaseAccessGateService } from '@app/global/case-access';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { ED_REFUSED_TEXT } from '@app/global/utility/module-permission/module-permission';
import { SESSION_ACCESS_SQL } from '../../events/realtime-socket-access';
import { RealtimeServerModule } from '../../realtime-server.module';
import { EXPORT_CALLER_ACCOUNT_SQL, EXPORT_FALLBACK_TRANSCRIPT_ID, EXPORT_FILE_SCOPE_SQL } from '../../services/export/export-file-access';
import { TranscriptExportFileController } from './transcript-exportfile.controller';

/*
 * Task 23: GET transcript/exportfile?cPath=<name> streams one PDF the transcript export wrote to
 * <ASSETS>/realtime-transcripts/exports (TranscriptpublishService.generateTranscriptDetail, file t_<cTransid>_<user>.pdf,
 * returned to the client as `path`). The folder used to be published without a token. Rule under test:
 *  - the token user only (never an id from the query);
 *  - fix round 1 (review I1): the token user's UserMaster row is read on every request: an inactive or missing account
 *    is refused, and the admin answer is that row's isAdmin, not the Redis flag set at sign-in;
 *  - a platform admin (by the database) is served;
 *  - anyone else: the file must be their own (owner part of the name), its transcript must be a real one (not the
 *    export placeholder), they must pass realtime-server's session rule for the transcript's session (SESSION_ACCESS_SQL:
 *    assignment or team, not ended, session not deleted), the access limit of the session's case, and Export / Download
 *    (ED) on that case;
 *  - 400 for anything but a plain t_<uuid>_<uuid>.pdf name; 404 only after the permission passed; no path, SQL or
 *    dependency text in any reply; attachment, nosniff, no-store.
 * Run through RealtimeServerModule's own middleware wiring (configure) and the global pipe and filter of main.ts.
 */

const SECRET = 'transcript-exportfile-secret';
const MEMBER = '11111111-1111-4111-8111-111111111111'; // on case A, ED allowed
const NOED = '22222222-2222-4222-8222-222222222222'; // on case A, Export / Download denied
const ENDED = '33333333-3333-4333-8333-333333333333'; // on case A, access ended
const STRANGER = '44444444-4444-4444-8444-444444444444'; // on no case
const OTHER = '55555555-5555-4555-8555-555555555555'; // on case A and case B
const ADMIN = '66666666-6666-4666-8666-666666666666'; // platform admin, on no case
const EDFAIL = '77777777-7777-4777-8777-777777777777'; // on case A; the permission read fails
// Fix round 1: the account row (UserMaster) decides, not the sign-in session.
const DEACT = '88888888-8888-4888-8888-888888888888'; // on case A, ED allowed, account set inactive after sign-in
const DEMOTED = '99999999-9999-4999-8999-999999999999'; // signed in as admin (Redis a:true); the database no longer says admin
const DEACT_ADMIN = 'aaaaaaaa-1111-4111-8111-111111111111'; // Redis a:true; the database says admin but inactive
const PROMOTED = 'bbbbbbbb-1111-4111-8111-111111111111'; // Redis a:false; the database says admin (made admin after sign-in)
const ACCFAIL = 'cccccccc-1111-4111-8111-111111111111'; // on case A; the account read fails
const ACCTHROW = 'dddddddd-1111-4111-8111-111111111111'; // on case A; the account read throws
const GHOST = 'eeeeeeee-1111-4111-8111-111111111111'; // a valid token, no UserMaster row

const CASE_A = 'aaaaaaaa-0000-4000-8000-00000000000a';
const CASE_B = 'bbbbbbbb-0000-4000-8000-00000000000b';
const SES_A = 'a5a5a5a5-0000-4000-8000-0000000000a5';
const SES_B = 'b5b5b5b5-0000-4000-8000-0000000000b5';
const TRANS_A = 'a1a1a1a1-0000-4000-8000-0000000000a1'; // published to SES_A
const TRANS_A2 = 'a2a2a2a2-0000-4000-8000-0000000000a2'; // also SES_A; no file on disk
const TRANS_B = 'b1b1b1b1-0000-4000-8000-0000000000b1'; // published to SES_B (case B)
const TRANS_NOSES = 'c1c1c1c1-0000-4000-8000-0000000000c1'; // no session (unpublished)
const TRANS_FAIL = 'd1d1d1d1-0000-4000-8000-0000000000d1'; // the scope look-up fails
const TRANS_THROW = 'e1e1e1e1-0000-4000-8000-0000000000e1'; // the scope look-up throws
const TRANS_LINK = 'f1f1f1f1-0000-4000-8000-0000000000f1'; // SES_A; the file is a link out of the folder
const TRANS_DIR = 'f2f2f2f2-0000-4000-8000-0000000000f2'; // SES_A; the name is a folder

const BROWSERS: Record<string, { id: string; a: boolean }> = {
  [MEMBER]: { id: 'b-member', a: false }, [NOED]: { id: 'b-noed', a: false }, [ENDED]: { id: 'b-ended', a: false },
  [STRANGER]: { id: 'b-stranger', a: false }, [OTHER]: { id: 'b-other', a: false }, [ADMIN]: { id: 'b-admin', a: true },
  [EDFAIL]: { id: 'b-edfail', a: false }, [DEACT]: { id: 'b-deact', a: false }, [DEMOTED]: { id: 'b-demoted', a: true },
  [DEACT_ADMIN]: { id: 'b-deact-admin', a: true }, [PROMOTED]: { id: 'b-promoted', a: false },
  [ACCFAIL]: { id: 'b-accfail', a: false }, [ACCTHROW]: { id: 'b-accthrow', a: false }, [GHOST]: { id: 'b-ghost', a: true },
};
/** UserMaster rows (cStatus 'A' -> bActive, isAdmin -> bAdmin); a user missing here has no row. */
let accounts: Record<string, { bActive: boolean | null; bAdmin: boolean | null }>;

const SCOPE: Record<string, { nSesid: string; nCaseid: string }> = {
  [TRANS_A]: { nSesid: SES_A, nCaseid: CASE_A }, [TRANS_A2]: { nSesid: SES_A, nCaseid: CASE_A },
  [TRANS_B]: { nSesid: SES_B, nCaseid: CASE_B }, [TRANS_LINK]: { nSesid: SES_A, nCaseid: CASE_A },
  [TRANS_DIR]: { nSesid: SES_A, nCaseid: CASE_A },
};
const SESSION_CASE: Record<string, string> = { [SES_A]: CASE_A, [SES_B]: CASE_B };
let members: Record<string, Set<string>>;
let ended: Set<string>;
let edDenied: Set<string>;

const LEAK = 'relation "transcript.Transcripts" does not exist at D:/srv/secret-assets';
const db = {
  rowQuery: jest.fn(async (sql: string, params: any[]) => {
    if (sql === EXPORT_CALLER_ACCOUNT_SQL) {
      if (params[0] === ACCFAIL) return { success: false, error: { message: LEAK } };
      if (params[0] === ACCTHROW) throw new Error(LEAK);
      const row = accounts[params[0]];
      return { success: true, data: row ? [row] : [] };
    }
    if (sql === EXPORT_FILE_SCOPE_SQL) {
      if (params[0] === TRANS_FAIL) return { success: false, error: { message: LEAK } };
      if (params[0] === TRANS_THROW) throw new Error(LEAK);
      const row = SCOPE[params[0]];
      return { success: true, data: row ? [row] : [] };
    }
    if (sql === SESSION_ACCESS_SQL) {
      const [nSesid, userId] = params;
      const nCaseid = SESSION_CASE[nSesid];
      const ok = !!nCaseid && members[nCaseid].has(userId) && !ended.has(userId);
      return { success: true, data: ok ? [{ '?column?': 1 }] : [] };
    }
    return { success: true, data: [] };
  }),
  executeRef: jest.fn(async (name: string, params: any) => {
    if (name !== 'pm_get_user_permission') return { success: false, error: { message: `unexpected ${name}` } };
    if (params.nMasterid === EDFAIL) return { success: false, error: { message: LEAK } };
    const denied = edDenied.has(params.nMasterid);
    return { success: true, data: [[{ jPermission: denied ? ['ED'] : [], jEnforced: ['ED'] }]] };
  }),
};
const gate = { check: jest.fn(async (): Promise<any> => ({ kind: 'pass' })) };
const rds = { getValue: jest.fn(async (key: string) => JSON.stringify(BROWSERS[key.replace('user/', '')] ?? null)), deleteValue: jest.fn() };

const ASSETS = fs.mkdtempSync(path.join(os.tmpdir(), 't23-exportfile-'));
const EXPORTS = path.join(ASSETS, 'realtime-transcripts', 'exports');
const config = { get: (k: string) => (k === 'JWT_SECRET' ? SECRET : k === 'ASSETS' ? ASSETS : undefined) };

const t = (cTransid: string, owner: string) => `t_${cTransid}_${owner}.pdf`;
/** Binary bytes (not valid UTF-8) so a text round trip would show. */
const bytesOf = (label: string) => Buffer.concat([Buffer.from('%PDF-1.4\n'), Buffer.from([0x00, 0xff, 0xfe, 0x80, 0x0d, 0x0a]), Buffer.from(label)]);
const FILES: Record<string, Buffer> = {};
for (const name of [
  t(TRANS_A, MEMBER), t(TRANS_A, NOED), t(TRANS_A, ENDED), t(TRANS_A, STRANGER), t(TRANS_A, OTHER), t(TRANS_A, EDFAIL),
  t(TRANS_B, MEMBER), t(TRANS_B, OTHER), t(TRANS_NOSES, MEMBER), t(EXPORT_FALLBACK_TRANSCRIPT_ID, MEMBER),
  t(TRANS_FAIL, MEMBER), t(TRANS_THROW, MEMBER),
  t(TRANS_A, DEACT), t(TRANS_A, DEMOTED), t(TRANS_A, DEACT_ADMIN), t(TRANS_A, ACCFAIL), t(TRANS_A, ACCTHROW), t(TRANS_A, GHOST),
  `s_${SES_A}.pdf`, `output${SES_A}.html`, `t_${TRANS_A}_${MEMBER}.html`, `t_${TRANS_A}_${MEMBER}_wi.pdf`,
]) {
  FILES[name] = bytesOf(name);
}
fs.mkdirSync(EXPORTS, { recursive: true });
for (const [name, bytes] of Object.entries(FILES)) fs.writeFileSync(path.join(EXPORTS, name), bytes);
fs.mkdirSync(path.join(EXPORTS, 'sub'));
fs.writeFileSync(path.join(EXPORTS, 'sub', t(TRANS_A, MEMBER)), bytesOf('in a subfolder'));
fs.writeFileSync(path.join(ASSETS, 'realtime-transcripts', `s_${SES_A}.json`), 'RAW-TRANSCRIPT');
fs.writeFileSync(path.join(ASSETS, 'secret.txt'), 'SECRET-OUTSIDE');
fs.mkdirSync(path.join(EXPORTS, t(TRANS_DIR, MEMBER)));
let canLink = true;
try {
  fs.symlinkSync(path.join(ASSETS, 'secret.txt'), path.join(EXPORTS, t(TRANS_LINK, MEMBER)), 'file');
} catch {
  canLink = false; // Windows without the symlink right: the link test is reported as skipped
}

@Module({
  controllers: [TranscriptExportFileController],
  providers: [
    { provide: DbService, useValue: db },
    { provide: RedisDbService, useValue: rds },
    { provide: ConfigService, useValue: config },
    { provide: CaseAccessGateService, useValue: gate },
  ],
})
class HarnessModule implements NestModule {
  configure(consumer: MiddlewareConsumer) {
    // RealtimeServerModule's own wiring: RealtimeAuthMiddleware must cover the new controller.
    (RealtimeServerModule.prototype as any).configure.call(this, consumer);
  }
}

const bearer = (u: string) => ({ Authorization: `Bearer ${jwt.sign({ userId: u, broweserId: BROWSERS[u].id }, SECRET)}` });
const binary = (res: any, cb: (err: Error | null, body: Buffer) => void) => {
  const chunks: Buffer[] = [];
  res.on('data', (c: Buffer) => chunks.push(c));
  res.on('end', () => cb(null, Buffer.concat(chunks)));
};
const refusedText = (res: any) => JSON.parse(res.body.detailedError).message;
const NOT_PERMITTED = 'You are not permitted to download this file';

describe('GET transcript/exportfile: the caller\'s own transcript export, checked on every request', () => {
  let app: INestApplication;
  let open: jest.SpyInstance;
  const http = () => request(app.getHttpServer());
  const get = (cPath: string, u?: string, extra = '') => {
    const r = http().get(`/transcript/exportfile?cPath=${encodeURIComponent(cPath)}${extra}`).buffer(true).parse(binary);
    return u ? r.set(bearer(u)) : r;
  };
  const json = (res: any) => JSON.parse(res.body.toString('utf8'));
  const expectNoLeak = (res: any) => {
    const text = Buffer.isBuffer(res.body) ? res.body.toString('latin1') : JSON.stringify(res.body);
    for (const bad of [ASSETS, EXPORTS, 'secret-assets', 'SELECT', 'relation', 'ENOENT', 'EISDIR', 'D:/srv', 'SECRET-OUTSIDE', 'RAW-TRANSCRIPT']) {
      expect({ bad, found: text.includes(bad) }).toEqual({ bad, found: false });
    }
  };

  beforeAll(async () => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    const moduleRef = await Test.createTestingModule({ imports: [HarnessModule] }).compile();
    app = moduleRef.createNestApplication({ logger: false });
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
    app.useGlobalFilters(new HttpErrorFilter());
    await app.init();
  });

  afterAll(async () => {
    await app?.close();
    jest.restoreAllMocks();
    fs.rmSync(ASSETS, { recursive: true, force: true }); // this spec's own temp folder only
  });

  beforeEach(() => {
    jest.clearAllMocks();
    // DEACT ... GHOST are on case A with ED: only their account row can refuse them.
    members = {
      [CASE_A]: new Set([MEMBER, NOED, ENDED, OTHER, EDFAIL, DEACT, DEMOTED, DEACT_ADMIN, ACCFAIL, ACCTHROW, GHOST]),
      [CASE_B]: new Set([OTHER]),
    };
    accounts = {};
    for (const id of Object.keys(BROWSERS)) accounts[id] = { bActive: true, bAdmin: false };
    accounts[ADMIN] = { bActive: true, bAdmin: true };
    accounts[DEACT] = { bActive: false, bAdmin: false };
    accounts[DEACT_ADMIN] = { bActive: false, bAdmin: true };
    accounts[PROMOTED] = { bActive: true, bAdmin: true };
    delete accounts[GHOST];
    ended = new Set([ENDED]);
    edDenied = new Set([NOED]);
    gate.check.mockImplementation(async () => ({ kind: 'pass' }));
    delete process.env.CASE_ACCESS_ENFORCE;
    open?.mockRestore();
    open = jest.spyOn(fs.promises, 'open'); // the route opens the file only once every check has passed
  });

  const expectServed = (res: any, name: string) => {
    expect(res.status).toBe(200);
    expect(Buffer.compare(res.body, FILES[name])).toBe(0);
    expect(res.headers['content-type']).toBe('application/pdf');
    expect(res.headers['content-disposition']).toBe(`attachment; filename="${name}"`);
    expect(res.headers['x-content-type-options']).toBe('nosniff');
    expect(res.headers['cache-control']).toBe('no-store');
    expect(res.headers['content-length']).toBe(String(FILES[name].length));
  };
  const expectForbidden = (res: any) => {
    expect(res.status).toBe(403);
    expect(refusedText({ body: json(res) })).toBe(NOT_PERMITTED);
    expectNoLeak(res);
  };
  const expectNothingRead = () => expect(open).not.toHaveBeenCalled();

  it('serves a case member with Export / Download their own export: the same bytes, attachment, nosniff, no-store', async () => {
    const res = await get(t(TRANS_A, MEMBER), MEMBER);
    expectServed(res, t(TRANS_A, MEMBER));
    // The token user's account row, then the server-side scope from the transcript row, the session rule with the token
    // user, ED on that case.
    expect(db.rowQuery.mock.calls[0]).toEqual([EXPORT_CALLER_ACCOUNT_SQL, [MEMBER]]);
    expect(db.rowQuery).toHaveBeenCalledWith(EXPORT_FILE_SCOPE_SQL, [TRANS_A]);
    expect(db.rowQuery).toHaveBeenCalledWith(SESSION_ACCESS_SQL, [SES_A, MEMBER]);
    expect(db.executeRef).toHaveBeenCalledWith('pm_get_user_permission', { nCaseid: CASE_A, nMasterid: MEMBER });
  });

  it('refuses a request with no token or a bad one, and reads nothing', async () => {
    const anon = await get(t(TRANS_A, MEMBER));
    expect(anon.status).toBe(403);
    expect(json(anon)).toEqual({ message: 'A token is required for authentication' });
    const forged = await http().get(`/transcript/exportfile?cPath=${t(TRANS_A, MEMBER)}`)
      .set({ Authorization: `Bearer ${jwt.sign({ userId: MEMBER, broweserId: 'b-member' }, 'not-the-secret')}` });
    expect(forged.status).toBe(401);
    expect(db.rowQuery).not.toHaveBeenCalledWith(EXPORT_FILE_SCOPE_SQL, expect.anything());
    expectNothingRead();
  });

  it('refuses a caller on no team of the case (their own file name), and reads nothing', async () => {
    expectForbidden(await get(t(TRANS_A, STRANGER), STRANGER));
    expect(db.executeRef).not.toHaveBeenCalled();
    expectNothingRead();
  });

  it('refuses a member without Export / Download with the Roles refusal, and reads nothing', async () => {
    const res = await get(t(TRANS_A, NOED), NOED);
    expect(res.status).toBe(403);
    expect(JSON.parse(json(res).detailedError)).toEqual({ msg: -1, value: ED_REFUSED_TEXT });
    expectNoLeak(res);
    expectNothingRead();
  });

  it('refuses a member whose access to the case has ended (session rule), and reads nothing', async () => {
    expectForbidden(await get(t(TRANS_A, ENDED), ENDED));
    expect(db.executeRef).not.toHaveBeenCalled();
    expectNothingRead();
  });

  it('with the access limit switched on: asks the gate for the session\'s case, refuses an ended verdict, 503 when unavailable', async () => {
    process.env.CASE_ACCESS_ENFORCE = 'true';
    gate.check.mockImplementation(async () => ({ kind: 'ended', nCaseid: CASE_A }));
    const res = await get(t(TRANS_A, MEMBER), MEMBER);
    expect(res.status).toBe(403);
    expect(gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    expect(db.executeRef).not.toHaveBeenCalled(); // the limit runs before the module check
    gate.check.mockImplementation(async () => ({ kind: 'unavailable' }));
    expect((await get(t(TRANS_A, MEMBER), MEMBER)).status).toBe(503);
    expectNothingRead();
    gate.check.mockImplementation(async () => ({ kind: 'pass' }));
    expectServed(await get(t(TRANS_A, MEMBER), MEMBER), t(TRANS_A, MEMBER));
  });

  it('with the access limit switched off, never asks the gate', async () => {
    expectServed(await get(t(TRANS_A, MEMBER), MEMBER), t(TRANS_A, MEMBER));
    expect(gate.check).not.toHaveBeenCalled();
  });

  it('serves an active platform admin (by the database) any export of the folder, with only the account look-up', async () => {
    const names = [t(TRANS_A, MEMBER), t(TRANS_B, OTHER), t(EXPORT_FALLBACK_TRANSCRIPT_ID, MEMBER), t(TRANS_NOSES, MEMBER)];
    for (const name of names) expectServed(await get(name, ADMIN), name);
    // One account read per request (no cache), and nothing else: no case, session or ED look-up.
    expect(db.rowQuery.mock.calls).toEqual(names.map(() => [EXPORT_CALLER_ACCOUNT_SQL, [ADMIN]]));
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  // Fix round 1 (review I1): account status and the admin answer come from UserMaster on every request.
  it('refuses the owner of the file once their account is inactive (team row, ED and access unchanged), before any case look-up', async () => {
    expectForbidden(await get(t(TRANS_A, DEACT), DEACT));
    expect(db.rowQuery.mock.calls).toEqual([[EXPORT_CALLER_ACCOUNT_SQL, [DEACT]]]);
    expect(db.executeRef).not.toHaveBeenCalled();
    expectNothingRead();
    // The same person with an active row is served: only the account status refused them.
    accounts[DEACT] = { bActive: true, bAdmin: false };
    expectServed(await get(t(TRANS_A, DEACT), DEACT), t(TRANS_A, DEACT));
  });

  it('a demoted admin (Redis still says admin, the database does not) is a member: another user\'s file is refused, their own served', async () => {
    expectForbidden(await get(t(TRANS_A, MEMBER), DEMOTED));
    expectForbidden(await get(t(TRANS_B, OTHER), DEMOTED));
    expectNothingRead();
    // Their own export goes through the member rule (session, limit, ED).
    expectServed(await get(t(TRANS_A, DEMOTED), DEMOTED), t(TRANS_A, DEMOTED));
    expect(db.rowQuery).toHaveBeenCalledWith(SESSION_ACCESS_SQL, [SES_A, DEMOTED]);
    expect(db.executeRef).toHaveBeenCalledWith('pm_get_user_permission', { nCaseid: CASE_A, nMasterid: DEMOTED });
  });

  it('an inactive admin is refused, and an admin made admin after sign-in (Redis says not) is served as admin', async () => {
    expectForbidden(await get(t(TRANS_A, MEMBER), DEACT_ADMIN));
    expectForbidden(await get(t(TRANS_A, DEACT_ADMIN), DEACT_ADMIN)); // their own file too
    expectNothingRead();
    expectServed(await get(t(TRANS_B, OTHER), PROMOTED), t(TRANS_B, OTHER));
  });

  it('a token whose user has no UserMaster row is refused (403); a failed or throwing account read is 503, never served', async () => {
    expectForbidden(await get(t(TRANS_A, GHOST), GHOST)); // Redis even says admin
    for (const u of [ACCFAIL, ACCTHROW]) {
      const res = await get(t(TRANS_A, u), u);
      expect({ u, status: res.status }).toEqual({ u, status: 503 });
      expect(JSON.parse(json(res).detailedError)).toEqual({ msg: -1, value: 'Try again' });
      expectNoLeak(res);
    }
    expect(db.rowQuery.mock.calls.every(([sql]) => sql === EXPORT_CALLER_ACCOUNT_SQL)).toBe(true);
    expect(db.executeRef).not.toHaveBeenCalled();
    expectNothingRead();
  });

  it('no 404 before every check passed: a missing file answers the account refusal first', async () => {
    // TRANS_A2 has no file on disk; each caller below would get 404 if the file were looked up first.
    expectForbidden(await get(t(TRANS_A2, DEACT), DEACT));
    expectForbidden(await get(t(TRANS_A2, MEMBER), DEMOTED));
    expectForbidden(await get(t(TRANS_A2, GHOST), GHOST));
    expect((await get(t(TRANS_A2, ACCFAIL), ACCFAIL)).status).toBe(503);
    expectNothingRead();
    // An active admin, and the active owner, do get the 404.
    expect((await get(t(TRANS_A2, MEMBER), ADMIN)).status).toBe(404);
    expect((await get(t(TRANS_A2, MEMBER), MEMBER)).status).toBe(404);
  });

  it('refuses another case\'s file, another member\'s file, an unpublished transcript and the export placeholder', async () => {
    expectForbidden(await get(t(TRANS_B, MEMBER), MEMBER)); // case B: MEMBER is not on it
    expectForbidden(await get(t(TRANS_A, OTHER), MEMBER)); // same case, OTHER's own marks
    expectForbidden(await get(t(TRANS_NOSES, MEMBER), MEMBER)); // no session: no case to check
    expectForbidden(await get(t(EXPORT_FALLBACK_TRANSCRIPT_ID, MEMBER), MEMBER)); // names no session of its own
    expectNothingRead();
    // OTHER, who is on both cases, gets their own case B file.
    expectServed(await get(t(TRANS_B, OTHER), OTHER), t(TRANS_B, OTHER));
  });

  it('decides on the token user, never an id the query carries', async () => {
    expectForbidden(await get(t(TRANS_A, OTHER), MEMBER, `&nMasterid=${OTHER}`));
    expectForbidden(await get(t(TRANS_A, MEMBER), STRANGER, `&nMasterid=${MEMBER}`));
    expect(db.rowQuery).not.toHaveBeenCalledWith(SESSION_ACCESS_SQL, [SES_A, MEMBER]);
    expectForbidden(await get(t(TRANS_A, MEMBER), NOED, `&nMasterid=${ADMIN}`));
    // A key the route does not take is refused by the global pipe.
    expect((await get(t(TRANS_A, MEMBER), MEMBER, `&nUserid=${MEMBER}`)).status).toBe(400);
    expectNothingRead();
  });

  it('checks again on every request: a revoked Export / Download, a removed member or a deactivated account is refused at once', async () => {
    expectServed(await get(t(TRANS_A, MEMBER), MEMBER), t(TRANS_A, MEMBER));
    edDenied.add(MEMBER);
    expect((await get(t(TRANS_A, MEMBER), MEMBER)).status).toBe(403);
    edDenied.delete(MEMBER);
    members[CASE_A].delete(MEMBER);
    expectForbidden(await get(t(TRANS_A, MEMBER), MEMBER));
    members[CASE_A].add(MEMBER);
    expectServed(await get(t(TRANS_A, MEMBER), MEMBER), t(TRANS_A, MEMBER));
    accounts[MEMBER] = { bActive: false, bAdmin: false }; // same signed-in browser, account switched off
    expectForbidden(await get(t(TRANS_A, MEMBER), MEMBER));
    // An admin demoted while signed in loses the admin path on the next request.
    expectServed(await get(t(TRANS_B, OTHER), ADMIN), t(TRANS_B, OTHER));
    accounts[ADMIN] = { bActive: true, bAdmin: false };
    expectForbidden(await get(t(TRANS_B, OTHER), ADMIN));
  });

  it('answers 400 for anything but a plain t_<uuid>_<uuid>.pdf name, to a member and an admin, and reads nothing', async () => {
    const own = t(TRANS_A, MEMBER);
    const names = [
      '', '.', '..', '../x.pdf', `../${own}`, `../../secret.txt`, `..\\${own}`, `sub/${own}`, `sub\\${own}`, `./${own}`,
      '/etc/passwd', `/${own}`, 'C:\\Windows\\win.ini', `C:${own}`, `\\\\server\\share\\${own}`, `${own}\u0000.txt`, `${own}\u0000`,
      `${own}/`, `${own}.`, ` ${own}`, `${own} `, `${own}::$DATA`, `%2e%2e%2f${own}`, `..%2f${own}`, `${own}%00`,
      `s_${SES_A}.pdf`, `output${SES_A}.html`, `t_${TRANS_A}_${MEMBER}.html`, `t_${TRANS_A}_${MEMBER}_wi.pdf`,
      `t_${TRANS_A}_${MEMBER}_merged.pdf`, `t_${TRANS_A}_1.pdf`, 'secret.txt', `t_${TRANS_A}.pdf`, `${own}.pdf`,
      `t_${TRANS_A}_${MEMBER}.PDF.exe`, `T_${TRANS_A}_${MEMBER}.pdf`, `t_${TRANS_A}_${MEMBER}.PDF`, `x${own}`, `${'a'.repeat(300)}.pdf`, `${own}\n`, `t_${TRANS_A}_${MEMBER}\n.pdf`,
    ];
    for (const u of [MEMBER, ADMIN]) {
      for (const cPath of names) {
        const res = await get(cPath, u);
        expect({ u, cPath, status: res.status }).toEqual({ u, cPath, status: 400 });
        expect(json(res)).toEqual({ message: 'Invalid file path' });
      }
      // Sent raw: percent-encoded once (Express decodes the query once), twice, a backslash, a NUL; and as an array or
      // an object (the global pipe's IsString).
      for (const raw of [
        `%2E%2E%2F${own}`, `%252E%252E%252F${own}`, `..%5C${own}`, `%2e%2e%5c${own}`, `${own}%00`, `%2F${own}`,
        `sub%2F${own}`, `${own}&cPath=${own}`, `x&cPath[]=${own}`, `[a]=${own}`,
      ]) {
        const res = await http().get(`/transcript/exportfile?cPath=${raw}`).set(bearer(u));
        expect({ u, raw, status: res.status }).toEqual({ u, raw, status: 400 });
        expectNoLeak(res);
      }
    }
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
    expectNothingRead();
  });

  it('answers 404 for a missing file only to a caller the rule lets through; a stranger gets 403 for the same name', async () => {
    const missing = await get(t(TRANS_A2, MEMBER), MEMBER);
    expect(missing.status).toBe(404);
    expectNoLeak(missing);
    expect(db.executeRef).toHaveBeenCalledWith('pm_get_user_permission', { nCaseid: CASE_A, nMasterid: MEMBER });
    expectForbidden(await get(t(TRANS_A2, STRANGER), STRANGER));
    expect((await get(t(TRANS_A2, ADMIN), ADMIN)).status).toBe(404);
    // A folder carrying a file's name is not a file.
    const dir = await get(t(TRANS_DIR, MEMBER), MEMBER);
    expect(dir.status).toBe(404);
    expectNoLeak(dir);
  });

  (canLink ? it : it.skip)('does not follow a link inside the folder to a file outside it (404 to a permitted caller)', async () => {
    const res = await get(t(TRANS_LINK, MEMBER), MEMBER);
    expect(res.status).toBe(404);
    expectNoLeak(res);
    expectNothingRead();
  });

  it('never serves when a look-up fails, and names no dependency text: scope 503, permission read 503', async () => {
    for (const name of [t(TRANS_FAIL, MEMBER), t(TRANS_THROW, MEMBER)]) {
      const res = await get(name, MEMBER);
      expect({ name, status: res.status }).toEqual({ name, status: 503 });
      expect(JSON.parse(json(res).detailedError)).toEqual({ msg: -1, value: 'Try again' });
      expectNoLeak(res);
    }
    const ed = await get(t(TRANS_A, EDFAIL), EDFAIL);
    expect(ed.status).toBe(503);
    expectNoLeak(ed);
    expectNothingRead();
  });

  it('answers 500 with fixed text when the export folder is not configured (no ASSETS), after the permission check', async () => {
    const assets = config.get;
    (config as any).get = (k: string) => (k === 'ASSETS' ? undefined : assets(k));
    try {
      const res = await get(t(TRANS_A, MEMBER), MEMBER);
      expect(res.status).toBe(500);
      expect(JSON.parse(json(res).detailedError).message).toBe('Could not download the file.');
      expectNoLeak(res);
      expect((await get(t(TRANS_A, STRANGER), STRANGER)).status).toBe(403);
    } finally {
      (config as any).get = assets;
    }
  });
});

describe('the export writer still names the files the way GET transcript/exportfile reads them', () => {
  // A rename or move in the writer must fail here, not silently turn every download into a 404 or a 403.
  const source = fs.readFileSync(path.join(__dirname, '../../services/transcript/transcript_publish.service.ts'), 'utf8');

  it.each([
    ['the PDF name', 'const pdfFile = `t_${formData.cTransid}_${index}.pdf`;'],
    ['the folder, under ASSETS', 'const outputDir = resolve(this.config.get(\'ASSETS\'), output);'],
    ['the folder name', 'const output = `realtime-transcripts/exports/`'],
    ['the returned name', 'path: `${pdfFile}`, name: \'export.pdf\''],
    ['the placeholder transcript', `query['cTransid'] = '${EXPORT_FALLBACK_TRANSCRIPT_ID}';`],
  ])('%s', (_what, text) => {
    expect(source.includes(text)).toBe(true);
  });
});
