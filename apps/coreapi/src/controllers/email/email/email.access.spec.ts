import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import { S3Client } from '@aws-sdk/client-s3';
import * as jwt from 'jsonwebtoken';
import * as request from 'supertest';
import { Readable } from 'stream';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { CaseAccessGateService } from '@app/global/case-access';
import { KEY_CASE_ACCESS_SQL, LEGACY_CASE_SQL } from '@app/global/utility/filesystem/case-file-access';
import { ED_REFUSED_TEXT } from '@app/global/utility/module-permission/module-permission';
import { EmailService } from '../../../services/email/email/email.service';
import { EmailController } from './email.controller';
import { EMAIL_DOCUMENT_IN_CASE_SQL, EXPORT_REQUIRED } from './email-access';
import { KEY_DOCUMENT_ACCESS_SQL, KEY_DOCUMENT_CASES_SQL, KEY_OWN_CASES_SQL } from 'apps/download/src/auth/download-access';
import { withActiveAccountCache } from '@app/global/middleware/account-status.testing';

// The .msg reader is a stand-in: the tests are about who may reach the bucket, not about parsing Outlook files.
jest.mock('../../../../../../assets/libs/msglib/MsgReader', () => ({
    __esModule: true,
    default: jest.fn().mockImplementation(() => ({
        getFileData: () => ({
            subject: 'Hearing bundle', senderName: 'Counsel', recipients: [],
            attachments: [{ fileName: 'exhibit.pdf', dataType: 'attachment', mimeType: 'application/pdf' }],
        }),
        getAttachment: () => ({ content: new Uint8Array(Buffer.from('ATTACHMENT-BYTES')) }),
    })),
}));

// GET email/getemailparse and email/getattechment through a real Nest HTTP app wired like CommonModule: the real
// controller and EmailService behind JwtMiddleware, with main.ts's global ValidationPipe and HttpErrorFilter. Only
// the database, Redis, config, the access-limit gate and the S3 client's send are fakes.

const SECRET = 'email-access-secret';
const MEMBER = '11111111-1111-4111-8111-111111111111'; // member of CASE only
const OUTSIDER = '22222222-2222-4222-8222-222222222222'; // member of OTHER_CASE only
const ADMIN = '33333333-3333-4333-8333-333333333333'; // global admin (UserMaster.isAdmin), on no team
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const OTHER_CASE = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const DOC = 'd0c0a0a0-a0a0-4a0a-8a0a-a0a0a0a0a0a0'; // document of CASE stored at KEY
const OTHER_DOC = 'd0c0b0b0-b0b0-4b0b-8b0b-b0b0b0b0b0b0'; // document of OTHER_CASE stored at OTHER_KEY
const KEY = `doc/case${CASE}/mail.msg`;
const OTHER_KEY = `doc/case${OTHER_CASE}/mail.msg`;

const INVALID = { msg: -1, value: 'Invalid file.' };
const REFUSED = { msg: -1, value: 'Case access required' };
const CHECK_FAILED = { msg: -1, value: 'Could not check access to this file.' };
const ED_REFUSED = { msg: -1, value: ED_REFUSED_TEXT };

const team = new Set([`${MEMBER}|${CASE}`, `${OUTSIDER}|${OTHER_CASE}`]);
const admins = new Set([ADMIN]);
// Legacy integer folders: CaseMaster.ZnCaseid. 777 is (wrongly) shared by two cases; 4242 names no case.
const AMB_1 = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const AMB_2 = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
const zn: Record<number, string[]> = { 1131: [CASE], 1085: [OTHER_CASE], 777: [AMB_1, AMB_2] };
const INT_KEY = 'doc/case1131/legacy.msg'; // a document of CASE stored under its legacy integer folder
const INT_DOC = 'd1d1d1d1-d1d1-4d1d-8d1d-d1d1d1d1d1d1';
const documents = [{ id: DOC, c: CASE, cPath: KEY }, { id: OTHER_DOC, c: OTHER_CASE, cPath: OTHER_KEY }, { id: INT_DOC, c: CASE, cPath: INT_KEY }];
const failing = { doc: false };
const rowQuery = jest.fn(async (sql: string, p: any[]) => {
    if (sql === LEGACY_CASE_SQL) return { success: true, data: [{ aCases: (zn[p[0]] ?? []).slice(0, 2) }] };
    if (sql === KEY_CASE_ACCESS_SQL) {
        // $2 a uuid case, or (the download app's read rule, kept by the merge) $3 a legacy integer folder.
        const [u, c, n] = p;
        const named = c ? [c] : (zn[n] ?? []);
        const aCases = named.filter((x) => team.has(`${u}|${x}`));
        return { success: true, data: [{ bAllowed: admins.has(u) || aCases.length > 0, bAdmin: admins.has(u), aCases }] };
    }
    // The download app's key limit and its document fallback (assertCanReadObject / assertKeyWithinLimit).
    if (sql === KEY_OWN_CASES_SQL) {
        const [u, c, n] = p;
        return { success: true, data: (c ? [c] : (zn[n] ?? [])).map((x) => ({ nCaseid: x, bMember: team.has(`${u}|${x}`) })) };
    }
    if (sql === KEY_DOCUMENT_ACCESS_SQL) return { success: true, data: [{ bAllowed: false, aCases: [] }] };
    if (sql === KEY_DOCUMENT_CASES_SQL) return { success: true, data: [] };
    if (sql === EMAIL_DOCUMENT_IN_CASE_SQL) {
        if (failing.doc) return { success: false, error: 'db down' };
        const [id, c, cPath] = p;
        return { success: true, data: [{ bInCase: documents.some((d) => d.id === id && d.c === c && d.cPath === cPath) }] };
    }
    return { success: false, error: 'unexpected SQL' };
});
// Export / Download (ED), as et_pm_get_user_permission answers it.
const edDenied = new Set<string>();
const edSwitch = { on: false };
const executeRef = jest.fn(async (fn: string, p: any) => (fn === 'pm_get_user_permission'
    ? { success: true, data: [[{ msg: 1, jPermission: edDenied.has(`${p.nMasterid}|${p.nCaseid}`) ? ['ED'] : null, jEnforced: edSwitch.on ? ['ED'] : [] }]] }
    : { success: true, data: [] }));
const db = { rowQuery, executeRef };
const rds = { getValue: jest.fn(withActiveAccountCache(async (key: string) => JSON.stringify({ id: 'browser-1', a: key === `user/${ADMIN}` }))), deleteValue: jest.fn() };
const gate = { check: jest.fn(async (): Promise<any> => ({ kind: 'pass' })) };
const CONFIG: Record<string, string> = { JWT_SECRET: SECRET, ATTACHMENT: 'attachment/', ATTACHMENT_URL: 'https://cdn.test/', DO_SPACES_BUCKET_NAME: 'bucket' };

@Module({
    controllers: [EmailController],
    providers: [
        EmailService,
        { provide: DbService, useValue: db },
        { provide: RedisDbService, useValue: rds },
        { provide: ConfigService, useValue: { get: (k: string) => CONFIG[k] } },
        { provide: CaseAccessGateService, useValue: gate },
    ],
})
class ProbeModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        consumer.apply(JwtMiddleware).forRoutes(EmailController);
    }
}

const token = (userId: string) => jwt.sign({ userId, broweserId: 'browser-1' }, SECRET);

describe('email routes: only files of the caller\'s cases (HTTP)', () => {
    let app: INestApplication;
    let send: jest.SpyInstance;
    let fetch: jest.SpyInstance;

    const parse = (cPath: string, nId: string | undefined, user: string) =>
        request(app.getHttpServer()).get('/email/getemailparse').query(nId === undefined ? { cPath } : { cPath, nId })
            .set('Authorization', `Bearer ${token(user)}`);
    const attachment = (cPath: string, nId: string, user: string) =>
        request(app.getHttpServer()).get('/email/getattechment').query({ cPath, nId })
            .set('Authorization', `Bearer ${token(user)}`).buffer(true).parse((res, cb) => {
                const chunks: Buffer[] = [];
                res.on('data', (c: Buffer) => chunks.push(Buffer.from(c)));
                res.on('end', () => cb(null, Buffer.concat(chunks).toString('utf8')));
            });
    const errorBody = (res: any) => JSON.parse((typeof res.body === 'string' ? JSON.parse(res.body) : res.body).detailedError);
    const noBucket = () => {
        expect(send).not.toHaveBeenCalled();
        expect(fetch).not.toHaveBeenCalled();
    };
    const ROUTES: Array<[string, (cPath: string, user: string) => request.Test]> = [
        ['getemailparse', (cPath, user) => parse(cPath, DOC, user)],
        ['getattechment', (cPath, user) => attachment(cPath, '0', user)],
    ];

    beforeAll(async () => {
        jest.spyOn(console, 'log').mockImplementation(() => undefined);
        jest.spyOn(console, 'error').mockImplementation(() => undefined);
        const moduleRef = await Test.createTestingModule({ imports: [ProbeModule] }).compile();
        app = moduleRef.createNestApplication({ logger: false });
        app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
        app.useGlobalFilters(new HttpErrorFilter());
        await app.init();
    });
    afterAll(async () => {
        await app?.close();
        jest.restoreAllMocks();
    });
    beforeEach(() => {
        rowQuery.mockClear();
        executeRef.mockClear();
        gate.check.mockReset().mockImplementation(async () => ({ kind: 'pass' }));
        edDenied.clear();
        edSwitch.on = false;
        failing.doc = false;
        send?.mockRestore();
        fetch?.mockRestore();
        send = jest.spyOn(S3Client.prototype, 'send').mockImplementation(async (command: any) =>
            (command?.constructor?.name === 'GetObjectCommand' ? { Body: Readable.from([Buffer.from('MSG-BYTES')]) } : {}) as any);
        fetch = jest.spyOn(EmailService.prototype, 'downloadFileFromS3');
    });

    it('a query that arrives decoded (%2e%2e -> ..) is refused as a climb (400, no bucket)', async () => {
        const res = await request(app.getHttpServer())
            .get(`/email/getemailparse?nId=${DOC}&cPath=doc%2Fcase${CASE}%2F%2e%2e%2Fcase${OTHER_CASE}%2Fmail.msg`)
            .set('Authorization', `Bearer ${token(MEMBER)}`);
        expect(res.status).toBe(400);
        noBucket();
    });

    describe.each(ROUTES)('%s', (route, call) => {
        it('refuses a key of another case with 403 and touches no bucket', async () => {
            const res = await call(OTHER_KEY, MEMBER);
            expect(res.status).toBe(403);
            expect(errorBody(res)).toEqual(REFUSED);
            noBucket();
        });

        it.each([
            ['a key of no case', 'exports/x.msg'],
            ['a parent climb', '../x'],
            ['a leading slash', `/doc/case${CASE}/mail.msg`],
            ['a climb from one case into another', `doc/case${CASE}/../case${OTHER_CASE}/mail.msg`],
            // supertest encodes '%', so the server receives the literal text %2e%2e (still encoded once)
            ['an encoded climb', `doc/case${CASE}/%2e%2e/case${OTHER_CASE}/mail.msg`],
            ['an encoded slash', `doc/case${CASE}/..%2fcase${OTHER_CASE}%2fmail.msg`],
        ])('refuses %s with 400 before any look-up, and touches no bucket', async (_label, cPath) => {
            const res = await call(cPath, MEMBER);
            expect(res.status).toBe(400);
            expect(errorBody(res)).toEqual(INVALID);
            expect(rowQuery).not.toHaveBeenCalled();
            noBucket();
        });

        it('serves a member of the key\'s case', async () => {
            const res = await call(KEY, MEMBER);
            expect(res.status).toBe(200);
            expect(fetch).toHaveBeenCalledWith(KEY);
        });

        it('serves a global admin who is on no team of the case', async () => {
            const res = await call(KEY, ADMIN);
            expect(res.status).toBe(200);
            expect(fetch).toHaveBeenCalledWith(KEY);
        });

        it('checks the verified caller, not an nMasterid the query names', async () => {
            const res = await call(KEY, OUTSIDER).query({ nMasterid: MEMBER });
            expect(res.status).toBe(403);
            noBucket();
        });

        it('answers 500 when membership cannot be checked, and touches no bucket', async () => {
            rowQuery.mockImplementationOnce(async () => ({ success: false, error: 'db down' }));
            const res = await call(KEY, MEMBER);
            expect(res.status).toBe(500);
            expect(errorBody(res)).toEqual(CHECK_FAILED);
            noBucket();
        });

        describe('with the access limit switched on', () => {
            const saved = process.env.CASE_ACCESS_ENFORCE;
            beforeEach(() => { process.env.CASE_ACCESS_ENFORCE = 'true'; });
            afterEach(() => { if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved; });

            it('refuses a member whose access has ended with the standard 403, and touches no bucket', async () => {
                gate.check.mockImplementation(async () => ({ kind: 'ended', nCaseid: CASE }));
                const res = await call(KEY, MEMBER);
                expect(res.status).toBe(403);
                expect(errorBody(res)).toEqual({ message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: CASE });
                expect(gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE }]);
                noBucket();
            });

            it('serves a member whose access has not ended', async () => {
                const res = await call(KEY, MEMBER);
                expect(res.status).toBe(200);
                // Once for allow()'s case limit and once for the download app's key limit (both kept by the merge).
                expect(gate.check).toHaveBeenCalledTimes(2);
            });
        });

        it('is an Export / Download route', () => {
            expect(EXPORT_REQUIRED[route as keyof typeof EXPORT_REQUIRED]).toBe(true);
        });

        it('refuses a member whose Export / Download is denied and switched on, with the owner sentence, and touches no bucket', async () => {
            edDenied.add(`${MEMBER}|${CASE}`);
            edSwitch.on = true;
            const res = await call(KEY, MEMBER);
            expect(res.status).toBe(403);
            expect(errorBody(res)).toEqual(ED_REFUSED);
            expect(executeRef).toHaveBeenCalledWith('pm_get_user_permission', { nCaseid: CASE, nMasterid: MEMBER });
            noBucket();
        });

        it('serves a member whose Export / Download is denied while the switch is off', async () => {
            edDenied.add(`${MEMBER}|${CASE}`);
            const res = await call(KEY, MEMBER);
            expect(res.status).toBe(200);
        });

        it('serves a global admin even with Export / Download switched on (no module limits an admin)', async () => {
            edSwitch.on = true;
            const res = await call(KEY, ADMIN);
            expect(res.status).toBe(200);
        });
    });

    describe('getemailparse: nId is the e-mail\'s own document of that case', () => {
        it('serves the parsed e-mail unchanged in shape, publishing copies under id_<nId>', async () => {
            const res = await parse(KEY, DOC, MEMBER);
            expect(res.status).toBe(200);
            expect(res.body.msg).toBe(1);
            expect(res.body.email.subject).toBe('Hearing bundle');
            expect(res.body.email.attachments[0].cPath).toBe(`attachment/id_${DOC}/exhibit.pdf`);
            expect(rowQuery).toHaveBeenCalledWith(EMAIL_DOCUMENT_IN_CASE_SQL, [DOC, CASE, KEY]);
            const put = send.mock.calls.map((c) => c[0]).find((c) => c?.constructor?.name === 'PutObjectCommand');
            expect(put.input.Key).toBe(`attachment/id_${DOC}/exhibit.pdf`);
        });

        it.each([
            ['a document of another case', OTHER_DOC],
            ['an id that names no document', 'e0e0e0e0-e0e0-4e0e-8e0e-e0e0e0e0e0e0'],
        ])('refuses %s with 403, and touches no bucket', async (_label, nId) => {
            const res = await parse(KEY, nId, MEMBER);
            expect(res.status).toBe(403);
            expect(errorBody(res)).toEqual(REFUSED);
            noBucket();
        });

        it('refuses a document of the case whose stored path is not cPath (403, no bucket)', async () => {
            documents.push({ id: 'f0f0f0f0-f0f0-4f0f-8f0f-f0f0f0f0f0f0', c: CASE, cPath: `doc/case${CASE}/other.msg` });
            try {
                const res = await parse(KEY, 'f0f0f0f0-f0f0-4f0f-8f0f-f0f0f0f0f0f0', MEMBER);
                expect(res.status).toBe(403);
                noBucket();
            } finally {
                documents.pop();
            }
        });

        it('refuses a global admin naming a document of another case (admin passes membership only)', async () => {
            const res = await parse(KEY, OTHER_DOC, ADMIN);
            expect(res.status).toBe(403);
            noBucket();
        });

        it('answers 500 when the document cannot be checked, and touches no bucket', async () => {
            failing.doc = true;
            const res = await parse(KEY, DOC, MEMBER);
            expect(res.status).toBe(500);
            expect(errorBody(res)).toEqual(CHECK_FAILED);
            noBucket();
        });

        it.each([
            ['missing', undefined],
            ['empty', ''],
            ['zero', '0'],
            ['an integer', '12'],
            ['a climb', '../x'],
            ['a uuid with a path', `${DOC}/../x`],
        ])('refuses an nId that is %s with 400 before any look-up, and touches no bucket', async (_label, nId) => {
            const res = await parse(KEY, nId, MEMBER);
            expect(res.status).toBe(400);
            expect(rowQuery).not.toHaveBeenCalled();
            noBucket();
        });
    });

    describe('legacy integer case folders doc/case<ZnCaseid>/...: the same checks on the one case the integer names', () => {
        const INT_ROUTES: Array<[string, (cPath: string, user: string, nId?: string) => request.Test]> = [
            ['getemailparse', (cPath, user, nId = INT_DOC) => parse(cPath, nId, user)],
            ['getattechment', (cPath, user) => attachment(cPath, '0', user)],
        ];

        describe.each(INT_ROUTES)('%s', (_route, call) => {
            it('serves a member of the case the integer names', async () => {
                const res = await call(INT_KEY, MEMBER);
                expect(res.status).toBe(200);
                expect(fetch).toHaveBeenCalledWith(INT_KEY);
                expect(rowQuery).toHaveBeenCalledWith(LEGACY_CASE_SQL, [1131]);
                expect(rowQuery).toHaveBeenCalledWith(KEY_CASE_ACCESS_SQL, [MEMBER, CASE, null]);
            });

            it('serves a global admin on no team, through the resolved case', async () => {
                const res = await call(INT_KEY, ADMIN);
                expect(res.status).toBe(200);
                expect(rowQuery).toHaveBeenCalledWith(KEY_CASE_ACCESS_SQL, [ADMIN, CASE, null]);
            });

            it('refuses the integer folder of another case with 403, and touches no bucket', async () => {
                const res = await call('doc/case1085/mail.msg', MEMBER);
                expect(res.status).toBe(403);
                expect(errorBody(res)).toEqual(REFUSED);
                noBucket();
            });

            it.each([['names no case', 'doc/case4242/mail.msg'], ['names two cases', 'doc/case777/mail.msg']])(
                'refuses an integer that %s with 403, even for a global admin, and touches no bucket', async (_l, cPath) => {
                    for (const user of [MEMBER, ADMIN]) {
                        const res = await call(cPath, user);
                        expect(res.status).toBe(403);
                        expect(errorBody(res)).toEqual(REFUSED);
                    }
                    expect(rowQuery.mock.calls.some((c) => c[0] === KEY_CASE_ACCESS_SQL)).toBe(false);
                    noBucket();
                });

            it.each([['a leading zero', 'doc/case01131/mail.msg'], ['case007', 'doc/case007/mail.msg'], ['a sign', 'doc/case-1/mail.msg'],
                ['an exponent', 'doc/case1e3/mail.msg'], ['a space', 'doc/case 12/mail.msg'], ['a huge number', 'doc/case99999999999999999999/mail.msg'],
                ['zero', 'doc/case0/mail.msg']])('refuses an integer folder with %s with 400 before any look-up, and touches no bucket', async (_l, cPath) => {
                const res = await call(cPath, MEMBER);
                expect(res.status).toBe(400);
                expect(errorBody(res)).toEqual(INVALID);
                expect(rowQuery).not.toHaveBeenCalled();
                noBucket();
            });

            it('refuses a member whose Export / Download is denied and switched on, with the owner sentence', async () => {
                edDenied.add(`${MEMBER}|${CASE}`);
                edSwitch.on = true;
                const res = await call(INT_KEY, MEMBER);
                expect(res.status).toBe(403);
                expect(errorBody(res)).toEqual(ED_REFUSED);
                expect(executeRef).toHaveBeenCalledWith('pm_get_user_permission', { nCaseid: CASE, nMasterid: MEMBER });
                noBucket();
            });

            describe('with the access limit switched on', () => {
                const saved = process.env.CASE_ACCESS_ENFORCE;
                beforeEach(() => { process.env.CASE_ACCESS_ENFORCE = 'true'; });
                afterEach(() => { if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved; });

                it('refuses a member whose access to the resolved case has ended, and touches no bucket', async () => {
                    gate.check.mockImplementation(async () => ({ kind: 'ended', nCaseid: CASE }));
                    const res = await call(INT_KEY, MEMBER);
                    expect(res.status).toBe(403);
                    expect(errorBody(res)).toMatchObject({ cCode: 'case_access_ended', nCaseid: CASE });
                    expect(gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE }]);
                    noBucket();
                });
            });
        });

        it.each([
            ['the same case\'s document stored under its uuid folder', DOC],
            ['a document of another case', OTHER_DOC],
        ])('getemailparse: refuses an integer key with nId of %s (403, no bucket)', async (_l, nId) => {
            const res = await parse(INT_KEY, nId, MEMBER);
            expect(res.status).toBe(403);
            expect(errorBody(res)).toEqual(REFUSED);
            noBucket();
        });

        it('getemailparse: the document check gets the resolved uuid and the integer key exactly', async () => {
            const res = await parse(INT_KEY, INT_DOC, MEMBER);
            expect(res.status).toBe(200);
            expect(rowQuery).toHaveBeenCalledWith(EMAIL_DOCUMENT_IN_CASE_SQL, [INT_DOC, CASE, INT_KEY]);
        });

        it('a uuid key still names its case directly (no legacy look-up)', async () => {
            const res = await parse(KEY, DOC, MEMBER);
            expect(res.status).toBe(200);
            expect(rowQuery.mock.calls.some((c) => c[0] === LEGACY_CASE_SQL)).toBe(false);
        });
    });

    describe('getattechment: nId is the attachment index', () => {
        it('streams the attachment the legacy 2.0 caller asks for (nId sent as a query string)', async () => {
            const res = await attachment(KEY, '0', MEMBER);
            expect(res.status).toBe(200);
            expect(res.body).toBe('ATTACHMENT-BYTES');
            expect(res.headers['content-disposition']).toBe('attachment; filename="exhibit.pdf"');
        });

        it.each([['negative', '-1'], ['a fraction', '1.5'], ['not a number', 'x'], ['too large', '100000'], ['missing', undefined]])(
            'refuses an index that is %s with 400 before any look-up, and touches no bucket', async (_label, nId) => {
                const res = await request(app.getHttpServer()).get('/email/getattechment')
                    .query(nId === undefined ? { cPath: KEY } : { cPath: KEY, nId }).set('Authorization', `Bearer ${token(MEMBER)}`);
                expect(res.status).toBe(400);
                expect(rowQuery).not.toHaveBeenCalled();
                noBucket();
            });
    });
});
