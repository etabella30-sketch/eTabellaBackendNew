import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as cookieParser from 'cookie-parser';
import * as jwt from 'jsonwebtoken';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { LEGACY_CASE_SQL } from '@app/global/utility/filesystem/case-file-access';
import { KEY_CASE_ACCESS_SQL, KEY_DOCUMENT_ACCESS_SQL, KEY_DOCUMENT_CASES_SQL, KEY_OWN_CASES_SQL } from 'apps/download/src/auth/download-access';
import { withActiveAccountCache } from '@app/global/middleware/account-status.testing';
import { EMAIL_DOCUMENT_IN_CASE_SQL } from './email-access';
import { CommonModule } from '../../../modules/common/common.module';
import { EmailService } from '../../../services/email/email/email.service';
import { EmailController } from './email.controller';

/*
 * GET /email/getemailparse reads a .msg object out of storage by the key the client names (cPath) and returns the
 * parsed e-mail. EmailController is mounted by CommonModule, which coreapi, download and export all import, under
 * CommonModule's own JwtMiddleware wiring: this harness uses that controller and that configure(), with the global
 * pipe and filter main.ts installs. Only Redis, the database, the access-limit gate and the e-mail service are stand-ins.
 * Rule under test: the token user must be able to read the key's case (team member, or platform admin) and, with the
 * access limit switched on, their access to that case must not have ended; a key that is not a case document is a 400.
 *
 * Merge of fix/rt-qa-2026-10-28 (security pass 2, S2) into the access-limit release: both rules now apply (see
 * email.access.spec.ts for S2's own cases). The refusal bodies are S2's ('Case access required', 'Invalid file.',
 * 'Could not check access to this file.'), a legacy integer folder is resolved to its one case, and a name holding an
 * encoded climb is refused (400) even inside the caller's own folder.
 */

const SECRET = 'email-access-secret';
const MEMBER = '11111111-1111-4111-8111-111111111111'; // team member of CASE_A
const ADMIN = '22222222-2222-4222-8222-222222222222'; // platform admin, on no team
const STRANGER = '33333333-3333-4333-8333-333333333333'; // team member of CASE_B only
const ENDED = '44444444-4444-4444-8444-444444444444'; // team member of CASE_A whose access has ended
const CASE_A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const CASE_B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const NID = 'd0c0a0a0-a0a0-4a0a-8a0a-a0a0a0a0a0a0';

const BROWSERS: Record<string, { id: string; a: boolean }> = {
    [MEMBER]: { id: 'browser-member', a: false },
    [ADMIN]: { id: 'browser-admin', a: true },
    [STRANGER]: { id: 'browser-stranger', a: false },
    [ENDED]: { id: 'browser-ended', a: false },
};
const cases = [{ id: CASE_A, zn: 1131 }, { id: CASE_B, zn: 1085 }];
const team = [{ u: MEMBER, c: CASE_A }, { u: ENDED, c: CASE_A }, { u: STRANGER, c: CASE_B }];
const admins = new Set([ADMIN]);
const member = (u: string, c: string) => team.some((t) => t.u === u && t.c === c);
const named = (c: string | null, zn: number | null) => cases.filter((k) => k.id === c || k.zn === zn);
/** The case a key's folder names (uuid or legacy integer); every document asked about is NID, filed in that folder. */
const caseOfKey = (cPath: string) => {
    const folder = /^doc\/case([^/]+)\//.exec(cPath)?.[1] ?? '';
    return cases.find((k) => k.id === folder.toLowerCase() || String(k.zn) === folder)?.id ?? null;
};

const rowQuery = jest.fn(async (sql: string, p: any[]): Promise<any> => {
    if (sql === KEY_CASE_ACCESS_SQL) {
        const [u, c, zn] = p;
        const aCases = named(c, zn).filter((k) => member(u, k.id)).map((k) => k.id);
        return { success: true, data: [{ bAllowed: admins.has(u) || aCases.length > 0, bAdmin: admins.has(u), aCases }] };
    }
    if (sql === KEY_DOCUMENT_ACCESS_SQL) return { success: true, data: [{ bAllowed: false, aCases: [] }] };
    if (sql === KEY_OWN_CASES_SQL) {
        const [u, c, zn] = p;
        return { success: true, data: named(c, zn).map((k) => ({ nCaseid: k.id, bMember: member(u, k.id) })) };
    }
    if (sql === KEY_DOCUMENT_CASES_SQL) return { success: true, data: [] };
    if (sql === LEGACY_CASE_SQL) return { success: true, data: [{ aCases: named(null, p[0]).map((k) => k.id) }] };
    if (sql === EMAIL_DOCUMENT_IN_CASE_SQL) {
        const [id, c, cPath] = p;
        return { success: true, data: [{ bInCase: id === NID && caseOfKey(cPath) === c }] };
    }
    return { success: false, error: 'unexpected SQL' };
});
// The look-up above, kept so a test that replaces it can put it back.
const rowQueryImpl = rowQuery.getMockImplementation()!;
const gate = {
    check: jest.fn(async (caller: any, sources: any[]): Promise<any> =>
        (caller?.userId === ENDED ? { kind: 'ended', nCaseid: sources[0]?.nCaseid } : { kind: 'pass' })),
};
// Export / Download (ED) as et_pm_get_user_permission answers it: nothing denied, nothing switched on.
const db = { rowQuery, executeRef: jest.fn(async () => ({ success: true, data: [[{ msg: 1, jPermission: null, jEnforced: [] }]] })) };
const rds = {
    getValue: jest.fn(withActiveAccountCache(async (key: string) => JSON.stringify(BROWSERS[key.replace('user/', '')] ?? null))),
    deleteValue: jest.fn(),
};
const email = {
    getemailparse: jest.fn(async (query: any) => ({ msg: 1, email: { subject: 'parsed' }, cPath: query.cPath })),
    downloadAttachment: jest.fn(async (_query: any, res: any) => { res.status(200).json({ msg: 1 }); }),
};

@Module({
    controllers: [EmailController],
    providers: [
        { provide: EmailService, useValue: email },
        { provide: DbService, useValue: db },
        { provide: CaseAccessGateService, useValue: gate },
        { provide: RedisDbService, useValue: rds },
        { provide: ConfigService, useValue: { get: (k: string) => (k === 'JWT_SECRET' ? SECRET : undefined) } },
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        // CommonModule's own wiring: JwtMiddleware on EmailController (and its other controllers, absent here).
        (CommonModule.prototype as any).configure.call(this, consumer);
    }
}

const bearer = (userId: string) => ({ Authorization: `Bearer ${jwt.sign({ userId, broweserId: BROWSERS[userId].id }, SECRET)}` });
const parseUrl = (cPath: string, extra = '') => `/email/getemailparse?cPath=${encodeURIComponent(cPath)}&nId=${NID}${extra}`;
const KEY_A = `doc/case${CASE_A}/dc_1.msg`;
const KEY_B = `doc/case${CASE_B}/dc_2.msg`;

describe('GET /email/getemailparse: only a reader of the key\'s case gets the parsed e-mail', () => {
    let app: INestApplication;
    const http = () => request(app.getHttpServer());
    const saved = process.env.CASE_ACCESS_ENFORCE;

    beforeAll(async () => {
        jest.spyOn(console, 'log').mockImplementation(() => undefined); // JwtMiddleware logs every request
        jest.spyOn(console, 'error').mockImplementation(() => undefined);
        const moduleRef = await Test.createTestingModule({ imports: [HarnessModule] }).compile();
        app = moduleRef.createNestApplication({ logger: false });
        app.use(cookieParser());
        app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
        app.useGlobalFilters(new HttpErrorFilter());
        await app.init();
    });

    afterAll(async () => {
        await app?.close();
        jest.restoreAllMocks();
    });

    beforeEach(() => {
        jest.clearAllMocks();
        process.env.CASE_ACCESS_ENFORCE = 'true';
    });

    afterEach(() => {
        if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    });

    it('refuses a non-member with the download app\'s 403 and reads nothing from storage', async () => {
        for (const cPath of [KEY_A, 'doc/case1131/dc_3.msg']) {
            const res = await http().get(parseUrl(cPath)).set(bearer(STRANGER));
            expect({ cPath, status: res.status }).toEqual({ cPath, status: 403 });
            expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Case access required' });
            expect(JSON.stringify(res.body)).not.toContain('doc/case');
        }
        expect(email.getemailparse).not.toHaveBeenCalled();
    });

    it('serves a member of the key\'s case (uuid and legacy integer folders) with the same service arguments as before', async () => {
        for (const cPath of [KEY_A, 'doc/case1131/dc_3.msg', `doc/case${CASE_A}/Re: offer (v2), final.msg`]) {
            const res = await http().get(parseUrl(cPath)).set(bearer(MEMBER));
            expect({ cPath, status: res.status }).toEqual({ cPath, status: 200 });
            expect(res.body).toMatchObject({ msg: 1, email: { subject: 'parsed' } });
        }
        expect(email.getemailparse.mock.calls).toEqual([
            [{ cPath: KEY_A, nId: NID, nMasterid: MEMBER }],
            [{ cPath: 'doc/case1131/dc_3.msg', nId: NID, nMasterid: MEMBER }],
            [{ cPath: `doc/case${CASE_A}/Re: offer (v2), final.msg`, nId: NID, nMasterid: MEMBER }],
        ]);
    });

    it('refuses an ended member with the access-limit 403 and reads nothing', async () => {
        const res = await http().get(parseUrl(KEY_A)).set(bearer(ENDED));
        expect(res.status).toBe(403);
        expect(JSON.parse(res.body.detailedError)).toEqual({ message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: CASE_A });
        expect(gate.check).toHaveBeenCalledWith({ userId: ENDED, isAdmin: false }, [{ nCaseid: CASE_A }]);
        expect(email.getemailparse).not.toHaveBeenCalled();
    });

    it('serves the same ended member while the access limit is switched off (no gate call)', async () => {
        delete process.env.CASE_ACCESS_ENFORCE;
        expect((await http().get(parseUrl(KEY_A)).set(bearer(ENDED))).status).toBe(200);
        expect(gate.check).not.toHaveBeenCalled();
        expect(email.getemailparse).toHaveBeenCalledTimes(1);
    });

    it('serves a platform admin any case\'s key, without asking the access-limit gate', async () => {
        for (const cPath of [KEY_B, 'doc/case1085/dc_4.msg']) {
            expect({ cPath, status: (await http().get(parseUrl(cPath)).set(bearer(ADMIN))).status }).toEqual({ cPath, status: 200 });
        }
        expect(gate.check).not.toHaveBeenCalled();
        expect(email.getemailparse).toHaveBeenCalledTimes(2);
    });

    it('answers 400 for a key that is not a case document (traversal, backslash, absolute, other folders), even to an admin', async () => {
        const keys = [
            '', 'export/acl-task18-probe.msg', 'profile/users/avatar.png', `doc/case${CASE_A}`, `doc/case${CASE_A}/`,
            `doc/case${CASE_A}/..`, `doc/case${CASE_A}/.`, `doc/case${CASE_A}/../case${CASE_B}/dc_2.msg`, `doc/case${CASE_A}/sub/dc_1.msg`,
            `doc/case${CASE_A}\\dc_1.msg`, `doc/case${CASE_A}/..\\..\\dc_1.msg`, `/doc/case${CASE_A}/dc_1.msg`, `C:\\doc\\case${CASE_A}\\dc_1.msg`,
            `\\\\server\\share\\dc_1.msg`, `doc//case${CASE_A}/dc_1.msg`, `doc/case${CASE_A}/dc_1.msg\u0000.txt`, 'doc/case0/dc_1.msg',
            'doc/caseabc/dc_1.msg', `DOC/case${CASE_A}/dc_1.msg`, 'http://169.254.169.254/latest/meta-data',
        ];
        for (const user of [MEMBER, ADMIN]) {
            for (const cPath of keys) {
                const res = await http().get(parseUrl(cPath)).set(bearer(user));
                expect({ user, cPath, status: res.status }).toEqual({ user, cPath, status: 400 });
                expect(JSON.stringify(res.body)).not.toContain('doc/case');
            }
        }
        // The same traversal sent percent-encoded once (Express decodes the query once).
        const once = await http().get(`/email/getemailparse?cPath=doc%2Fcase${CASE_A}%2F%2E%2E%2Fcase${CASE_B}%2Fdc_2.msg&nId=${NID}`).set(bearer(MEMBER));
        expect(once.status).toBe(400);
        expect(email.getemailparse).not.toHaveBeenCalled();
        expect(rowQuery).not.toHaveBeenCalled();
    });

    it('refuses a twice-encoded climb (400 to a non-member and a member of the named folder alike, nothing looked up)', async () => {
        // After Express' one decoding the name is the literal text "%2E%2E%2Fcase<B>%2Fdc_2.msg" inside case A's folder;
        // the S2 key rule decodes each segment once more and refuses the climb it then holds.
        const url = `/email/getemailparse?cPath=doc%2Fcase${CASE_A}%2F%252E%252E%252Fcase${CASE_B}%252Fdc_2.msg&nId=${NID}`;
        expect((await http().get(url).set(bearer(STRANGER))).status).toBe(400);
        expect((await http().get(url).set(bearer(MEMBER))).status).toBe(400);
        expect(rowQuery).not.toHaveBeenCalled();
        expect(email.getemailparse).not.toHaveBeenCalled();
    });

    it('answers 500 without the dependency text and reads nothing when the membership lookup fails', async () => {
        rowQuery.mockResolvedValueOnce({ success: false, error: 'relation "TeamRelation" does not exist' });
        const res = await http().get(parseUrl(KEY_A)).set(bearer(MEMBER));
        expect(res.status).toBe(500);
        expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to this file.' });
        expect(JSON.stringify(res.body)).not.toMatch(/TeamRelation|relation|doc\/case/);
        expect(email.getemailparse).not.toHaveBeenCalled();
    });

    it('answers 503 and reads nothing when the access-limit lookup fails', async () => {
        gate.check.mockImplementationOnce(async () => ({ kind: 'unavailable' }));
        try {
            const res = await http().get(parseUrl(KEY_A)).set(bearer(MEMBER));
            expect(res.status).toBe(503);
            expect(JSON.parse(res.body.detailedError)).toEqual({ message: 'Access check unavailable.', cCode: 'check_unavailable' });
            expect(JSON.stringify(res.body)).not.toContain('connection reset');
            expect(email.getemailparse).not.toHaveBeenCalled();
        } finally {
            rowQuery.mockImplementation(rowQueryImpl);
        }
    });

    it('runs as the token user, never the nMasterid the query names', async () => {
        const spoof = await http().get(parseUrl(KEY_A, `&nMasterid=${MEMBER}`)).set(bearer(STRANGER));
        expect(spoof.status).toBe(403);
        expect(rowQuery).toHaveBeenCalledWith(KEY_CASE_ACCESS_SQL, [STRANGER, CASE_A, null]);
        expect(email.getemailparse).not.toHaveBeenCalled();

        const own = await http().get(parseUrl(KEY_A, `&nMasterid=${ADMIN}`)).set(bearer(MEMBER));
        expect(own.status).toBe(200);
        expect(email.getemailparse).toHaveBeenCalledWith({ cPath: KEY_A, nId: NID, nMasterid: MEMBER });
    });

    it('still refuses a request with no credential (JwtMiddleware), whatever the query names', async () => {
        const res = await http().get(parseUrl(KEY_A, `&nMasterid=${MEMBER}`));
        expect(res.status).toBe(403);
        expect(email.getemailparse).not.toHaveBeenCalled();
    });
});

describe('GET /email/getemailparse is the same guarded handler in coreapi, download and export', () => {
    it('each app root mounts CommonModule, whose controllers include this EmailController', () => {
        /* eslint-disable @typescript-eslint/no-var-requires */
        const roots = {
            coreapi: require('../../../coreapi.module').CoreapiModule,
            download: require('apps/download/src/download.module').DownloadModule,
            export: require('apps/export/src/export.module').ExportModule,
        };
        /* eslint-enable @typescript-eslint/no-var-requires */
        for (const [app, root] of Object.entries(roots)) {
            expect({ app, mountsCommonModule: (Reflect.getMetadata('imports', root) ?? []).includes(CommonModule) })
                .toEqual({ app, mountsCommonModule: true });
        }
        expect(Reflect.getMetadata('controllers', CommonModule)).toContain(EmailController);
    });
});

/*
 * Task 31 (review C2): GET /email/getattechment read any .msg attachment by the storage key the client names, with no
 * check (phase-A inventory: coreapi, download and export, all through CommonModule). It now runs getemailparse's rule.
 * Over HTTP the route's DTO (nId @IsNumber, read from the query as text) answers 400 to every call today (pre-existing,
 * pinned below), so the rule is tested on the handler itself, as Nest calls it after the pipes.
 */
describe('GET /email/getattechment: the same rule as getemailparse (Task 31)', () => {
    const saved = process.env.CASE_ACCESS_ENFORCE;
    const controller = new EmailController(email as any, db as any, gate as any);
    const res = { status: () => ({ json: () => undefined }) } as any;
    const req = (user: string) => ({ etCaller: { userId: user, family: 'cloud-jwt', isPlatformAdmin: admins.has(user), caseScope: 'membership' } });
    const call = (user: string, cPath: string, isAdmin?: boolean) =>
        controller.getattechment({ cPath, nId: 0, nMasterid: user } as any, req(user), res, isAdmin);
    const status = async (p: Promise<unknown>) => p.then(() => 200, (e: any) => e?.getStatus?.() ?? 500);

    beforeEach(() => { jest.clearAllMocks(); rowQuery.mockImplementation(rowQueryImpl); process.env.CASE_ACCESS_ENFORCE = 'true'; });
    afterAll(() => { if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved; });

    it('refuses a non-member with 403 and reads nothing from storage', async () => {
        for (const cPath of [KEY_A, 'doc/case1131/dc_3.msg']) expect({ cPath, status: await status(call(STRANGER, cPath, false)) }).toEqual({ cPath, status: 403 });
        expect(email.downloadAttachment).not.toHaveBeenCalled();
    });

    it("serves a member of the key's case and a platform admin", async () => {
        expect(await status(call(MEMBER, KEY_A, false))).toBe(200);
        expect(await status(call(ADMIN, KEY_B, true))).toBe(200);
        expect(email.downloadAttachment).toHaveBeenCalledTimes(2);
    });

    it('refuses an ended member while the limit is on; serves them with it off', async () => {
        expect(await status(call(ENDED, KEY_A, false))).toBe(403);
        delete process.env.CASE_ACCESS_ENFORCE;
        expect(await status(call(ENDED, KEY_A, false))).toBe(200);
        expect(email.downloadAttachment).toHaveBeenCalledTimes(1);
    });

    it('answers 400 for a key that is not a case document and looks nothing up', async () => {
        for (const cPath of ['', 'export/x.msg', `doc/case${CASE_A}/../case${CASE_B}/dc_2.msg`]) {
            expect({ cPath, status: await status(call(ADMIN, cPath, true)) }).toEqual({ cPath, status: 400 });
        }
        expect(rowQuery).not.toHaveBeenCalled();
        expect(email.downloadAttachment).not.toHaveBeenCalled();
    });
});
