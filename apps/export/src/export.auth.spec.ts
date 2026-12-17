import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { APP_INTERCEPTOR } from '@nestjs/core';
import { Test } from '@nestjs/testing';
import * as cookieParser from 'cookie-parser';
import * as jwt from 'jsonwebtoken';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService, CaseAccessInterceptor } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { CASE_ACCESS_SQL, FILES_IN_CASE_SQL } from 'apps/download/src/auth/download-access';
import { issueDownloadTicket } from 'apps/download/src/auth/download-ticket';
import {
    DATA_EXPORT_CASE_SQL, DATA_EXPORT_READ_ACCESS_SQL, DATA_EXPORT_RERUN_ACCESS_SQL, EXPORT_KEY_ACCESS_SQL, EXPORT_KEY_CASES_SQL, EXPORT_RERUN_ACCESS_SQL,
} from './auth/export-access';
import { ExportModule } from './export.module';
import { ExportService } from './export.service';
import { ExportFileService } from './services/export-file/export-file.service';
import { DataExportService } from './services/data-export/data-export.service';
import { withActiveAccountCache } from '@app/global/middleware/account-status.testing';
import { ACTIVE_MEMBER_SQL } from '@app/global/utility/module-permission/card-key-check';
import { CASE_KEY_SQL } from '@app/global/utility/module-permission/case-keys';
import { EXP, EXP_DENIED } from '@app/global/utility/module-permission/exports-keys';

// A real Nest HTTP app built from the export app's own controller list and its own
// ExportModule.configure() (the middleware wiring), with the global pipe, filter and cookie parser
// main.ts installs. Only Redis, the database, config and the services behind the controllers are
// stand-ins, so what is tested is: who gets in (tickets, bearer, cookie) and what they may read or
// run (the gates in the controllers).

const SECRET = 'export-auth-secret';
const MEMBER = '11111111-1111-4111-8111-111111111111'; // team member of CASE_A
const ADMIN = '22222222-2222-4222-8222-222222222222'; // global admin, on no team
const STRANGER = '33333333-3333-4333-8333-333333333333'; // team member of CASE_B only
const COLLEAGUE = '44444444-4444-4444-8444-444444444444'; // team member of CASE_A, not MEMBER
const CASE_A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const CASE_B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const DOC_A = 'd0c0a0a0-a0a0-4a0a-8a0a-a0a0a0a0a0a0'; // document of CASE_A
const DOC_B = 'd0c0b0b0-b0b0-4b0b-8b0b-b0b0b0b0b0b0'; // document of CASE_B

const BROWSERS: Record<string, { id: string; a: boolean }> = {
    [MEMBER]: { id: 'browser-member', a: false },
    [ADMIN]: { id: 'browser-admin', a: true },
    [STRANGER]: { id: 'browser-stranger', a: false },
    [COLLEAGUE]: { id: 'browser-colleague', a: false },
};

// Exports and the paths they recorded (ExportMaster.cExppath / ExportDetail.cPath), in the shapes
// dev holds: ed<uuid>, ed<int>, ex<int>, and the merged ex<uuid> the current code writes.
const EXP_A1 = 'e1e1e1e1-e1e1-4e1e-8e1e-e1e1e1e1e1e1';
const EXP_A2 = 'e2e2e2e2-e2e2-4e2e-8e2e-e2e2e2e2e2e2';
const EXP_B1 = 'eb1eb1eb-eb1e-4b1e-8b1e-b1eb1eb1eb1e';
const A_SINGLE = 'export/ed5c0de5c0-de5c-4de5-8de5-c0de5c0de5c0/modified.pdf';
const A_PAGED = 'export/ed6c0de6c0-de6c-4de6-8de6-c0de6c0de6c0/modified_1.pdf';
const A_MERGED = `export/ex${EXP_A2}/final.pdf`;
const A_LEGACY_ED = 'export/ed987/modified.pdf';
const A_LEGACY_EX = 'export/ex1234/final_1.pdf';
const B_SINGLE = 'export/ed7c0de7c0-de7c-4de7-8de7-c0de7c0de7c0/modified.pdf';
const CASE_C = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const EXP_A3 = 'e3e3e3e3-e3e3-4e3e-8e3e-e3e3e3e3e3e3';
const EXP_C1 = 'ec1ec1ec-ec1e-4c1e-8c1e-c1ec1ec1ec1e';
const SHARED = `export/ex${EXP_A3}/shared.pdf`;
const exportsTable = [
    { id: EXP_A1, c: CASE_A, creator: MEMBER, paths: [A_SINGLE, A_PAGED, A_LEGACY_ED, A_LEGACY_EX] },
    { id: EXP_A2, c: CASE_A, creator: COLLEAGUE, paths: [A_MERGED] },
    { id: EXP_B1, c: CASE_B, creator: STRANGER, paths: [B_SINGLE] },
    // One file recorded by exports of two cases MEMBER is on (CASE_A and CASE_C): granted through either case.
    { id: EXP_A3, c: CASE_A, creator: MEMBER, paths: [SHARED] },
    { id: EXP_C1, c: CASE_C, creator: MEMBER, paths: [SHARED] },
];
// Case-data exports (OutputDataExport). DX_LEFT: MEMBER made it on CASE_B, a case MEMBER has since
// been taken off (MEMBER is not on CASE_B's team).
const DX_A = 'da0a0a0a-0a0a-4a0a-8a0a-0a0a0a0a0a0a';
const DX_LEFT = 'da1e1e1e-1e1e-4e1e-8e1e-1e1e1e1e1e1e';
const DX_ADMIN = 'daadadad-adad-4ada-8ada-dadadadadada';
const dataExportsTable = [
    { id: DX_A, c: CASE_A, creator: MEMBER, cType: 'doclinks' },
    { id: DX_LEFT, c: CASE_B, creator: MEMBER, cType: 'facts' },
    { id: DX_ADMIN, c: CASE_B, creator: ADMIN, cType: 'tags' },
];
const team = [{ u: MEMBER, c: CASE_A }, { u: COLLEAGUE, c: CASE_A }, { u: STRANGER, c: CASE_B }, { u: MEMBER, c: CASE_C }];
const admins = new Set([ADMIN]);
const docCase: Record<string, string> = { [DOC_A]: CASE_A, [DOC_B]: CASE_B };
const member = (u: string, c: string) => team.some((t) => t.u === u && t.c === c);
const row = (bAllowed: boolean, extra: Record<string, unknown> = {}) => ({ success: true, data: [{ bAllowed, ...extra }] });

// Export / Download (ED) per user and case, as et_pm_get_user_permission answers it (null jPermission = global admin).
const edDenied = new Set<string>(); // `${user}|${case}`
const edSwitch = { on: false };
// Exports and outputs keys (card 9), as et_my_case_allows answers them: on unless listed here (`${user}|${case}|${key}`);
// a global admin always. keyDown: the key read fails.
const keysOff = new Set<string>();
const keyDown = { on: false };
const executeRef = jest.fn(async (fn: string, p: any) => (fn === 'pm_get_user_permission'
    ? { success: true, data: [[{ msg: 1, jPermission: admins.has(p.nMasterid) ? null : (edDenied.has(`${p.nMasterid}|${p.nCaseid}`) ? ['ED'] : null),
        jEnforced: edSwitch.on ? ['ED'] : [] }]] }
    : { success: true, data: [] }));

const lookups = async (sql: string, p: any[]) => {
    if (sql === EXPORT_KEY_ACCESS_SQL) {
        const [u, key] = p;
        const recorded = exportsTable.filter((e) => e.paths.includes(key));
        const mine = recorded.filter((e) => e.creator === u && member(u, e.c));
        const aCases = [...new Set(mine.map((e) => e.c))];
        return row(recorded.some((e) => admins.has(u)) || mine.length > 0, { bAdmin: admins.has(u), aCases });
    }
    if (sql === EXPORT_RERUN_ACCESS_SQL) {
        const [u, id] = p;
        return row(exportsTable.some((e) => e.id === id && e.creator === u && (admins.has(u) || member(u, e.c))),
            { bAdmin: admins.has(u), nCaseid: exportsTable.find((e) => e.id === id)?.c ?? null });
    }
    if (sql === CASE_ACCESS_SQL) {
        const [u, c, s] = p;
        return row([CASE_A, CASE_B].includes(c) && s === null && (admins.has(u) || member(u, c)));
    }
    if (sql === FILES_IN_CASE_SQL) {
        const [c, ids] = p;
        return row(!ids.some((id: string) => id in docCase && docCase[id] !== c));
    }
    // the access limit's look-up of the case an export file belongs to (only asked while CASE_ACCESS_ENFORCE is on)
    if (sql === EXPORT_KEY_CASES_SQL) return { success: true, data: exportsTable.filter((e) => e.paths.includes(p[0])).map((e) => ({ nCaseid: e.c })) };
    if (sql === DATA_EXPORT_RERUN_ACCESS_SQL) {
        const [u, id] = p;
        const dx = dataExportsTable.find((e) => e.id === id);
        return row(dataExportsTable.some((e) => e.id === id && e.creator === u && (admins.has(u) || member(u, e.c))),
            { bAdmin: admins.has(u), nCaseid: dx?.c ?? null, cType: dx?.cType ?? null });
    }
    if (sql === DATA_EXPORT_READ_ACCESS_SQL) {
        const [u, id] = p;
        return row(dataExportsTable.some((e) => e.id === id && e.creator === u && (admins.has(u) || member(u, e.c))),
            { bAdmin: admins.has(u), nCaseid: dataExportsTable.find((e) => e.id === id)?.c ?? null });
    }
    // the access limit's look-up of a case-data export's case (only asked while CASE_ACCESS_ENFORCE is on)
    if (sql === DATA_EXPORT_CASE_SQL) {
        return { success: true, data: dataExportsTable.filter((e) => e.id === p[0]).map((e) => ({ nCaseid: e.c })) };
    }
    if (sql === ACTIVE_MEMBER_SQL) return { success: true, data: [{ ok: member(p[1], p[0]) }] };
    if (sql === CASE_KEY_SQL) {
        const [c, u, k] = p;
        if (keyDown.on) return { success: false, error: 'db down' };
        return { success: true, data: [{ ok: admins.has(u) || !keysOff.has(`${u}|${c}|${k}`) }] };
    }
    return { success: false, error: 'unexpected SQL' };
};
const gate = { check: jest.fn(async (..._args: unknown[]): Promise<any> => ({ kind: 'pass' })) };
const rowQuery = jest.fn(lookups);
const db = { rowQuery, executeRef };
const boundBrowser = withActiveAccountCache(async (key: string) => JSON.stringify(BROWSERS[key.replace('user/', '')] ?? null));
const rds = {
    getValue: jest.fn(boundBrowser),
    deleteValue: jest.fn(),
};
const exportService = {
    downloadFile: jest.fn(async (query: any, res: any) => { res.status(200).json({ streamed: { ...query } }); }),
};
const exportFileService = {
    exportWithannot: jest.fn(async () => ({ nExportid: 'new-export' })),
    startExportProcess: jest.fn(async (q: any) => ({ started: { ...q } })),
};
const dataExportService = {
    createExport: jest.fn(async (body: any) => ({ msg: 1, nExportid: 'data-export', nMasterid: body.nMasterid })),
    regenerate: jest.fn(async (body: any) => ({ msg: 1, nExportid: body.nExportid })),
    getUrl: jest.fn(async () => ({ cUrl: 'https://spaces.example/data.xlsx?sig=x' })),
    deleteExport: jest.fn(async () => ({ msg: 1 })),
    list: jest.fn(async () => []),
};

@Module({
    controllers: Reflect.getMetadata('controllers', ExportModule),
    providers: [
        { provide: ExportService, useValue: exportService },
        { provide: ExportFileService, useValue: exportFileService },
        { provide: DataExportService, useValue: dataExportService },
        { provide: DbService, useValue: db },
        { provide: CaseAccessGateService, useValue: gate },
        { provide: RedisDbService, useValue: rds },
        { provide: ConfigService, useValue: { get: (k: string) => (k === 'JWT_SECRET' ? SECRET : undefined) } },
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (ExportModule.prototype as any).configure?.call(this, consumer);
    }
}

const session = (userId: string, secret = SECRET) => jwt.sign({ userId, broweserId: BROWSERS[userId].id }, secret);
const bearer = (userId: string) => ({ Authorization: `Bearer ${session(userId)}` });
const fileUrl = (cPath: string, extra = '') => `/download?cPath=${encodeURIComponent(cPath)}&cFilename=Exhibit%201.pdf&v=1695000000000${extra}`;

/** A valid export-file/exportwithannot body (ExportFilewithAnnot). */
const annotBody = (nCaseid: string | undefined, jFiles: string[]) => ({
    cPdftype: 'S', bPagination: false, bDoc: true, bFact: true, bQfact: true, bCoverpg: true, bFitpg: true,
    cDsize: 'S', cFsize: 'S', cQFsize: 'S', cOrientation: 'A', cPgsize: 'A4', cTranscript: 'N',
    jFContact: [], jFIssue: [], jQFContact: [], jQFIssue: [], jPages: [], jFiles, nCaseid,
});

describe('export app: sign-in and gates', () => {
    let app: INestApplication;
    let logSpy: jest.SpyInstance;
    const http = () => request(app.getHttpServer());

    const ticketFor = async (userId: string): Promise<string> => {
        const res = await http().get('/download/ticket').set(bearer(userId));
        expect(res.status).toBe(200);
        return res.body.ticket;
    };

    beforeAll(async () => {
        logSpy = jest.spyOn(console, 'log').mockImplementation(() => undefined); // JwtMiddleware and the controller log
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
        // Drop a one-off answer a test queued but no gate consumed, so it cannot leak into the next test.
        rowQuery.mockReset().mockImplementation(lookups);
        rds.getValue.mockReset().mockImplementation(boundBrowser);
    });

    describe('GET /download needs a signed-in caller', () => {
        it('refuses a request with no credential, whatever nMasterid the query names', async () => {
            // nginx sends /export/download?... as /download?...; Express also ignores case and a trailing slash.
            const url = fileUrl(A_SINGLE, `&nMasterid=${MEMBER}`);
            for (const u of [url, url.replace('/download?', '/download/?'), url.replace('/download?', '/DOWNLOAD?')]) {
                const res = await http().get(u);
                expect({ u, status: res.status }).toEqual({ u, status: 403 });
            }
            expect(exportService.downloadFile).not.toHaveBeenCalled();
        });

        it('serves the bearer-token user, not the nMasterid in the query', async () => {
            const res = await http().get(fileUrl(A_SINGLE, `&nMasterid=${STRANGER}`)).set(bearer(MEMBER));
            expect(res.status).toBe(200);
            expect(res.body.streamed).toEqual({ cPath: A_SINGLE, cFilename: 'Exhibit 1.pdf', v: '1695000000000', nMasterid: MEMBER });
        });

        it('accepts the httpOnly access_token cookie (same-host <a href> / window.open downloads)', async () => {
            const res = await http().get(fileUrl(A_SINGLE)).set('Cookie', `access_token=${session(MEMBER)}`);
            expect(res.status).toBe(200);
            expect(exportService.downloadFile).toHaveBeenCalledTimes(1);
        });

        it('refuses a token signed with another key, and one whose browser is no longer bound', async () => {
            expect((await http().get(fileUrl(A_SINGLE)).set({ Authorization: `Bearer ${session(MEMBER, 'not-the-secret')}` })).status).toBe(401);
            const stale = jwt.sign({ userId: MEMBER, broweserId: 'old-browser' }, SECRET);
            expect((await http().get(fileUrl(A_SINGLE)).set({ Authorization: `Bearer ${stale}` })).status).toBe(401);
            expect(exportService.downloadFile).not.toHaveBeenCalled();
        });
    });

    describe('download tickets (?dlt=)', () => {
        it('GET /download/ticket issues a short-lived, uncached ticket to a bearer session only', async () => {
            const res = await http().get('/download/ticket').set(bearer(MEMBER));
            expect(res.status).toBe(200);
            expect(res.headers['cache-control']).toBe('no-store');
            expect(res.body).toEqual({ msg: 1, param: 'dlt', ticket: expect.any(String), expiresIn: 60 });
            expect((await http().get('/download/ticket')).status).toBe(403);
            expect((await http().get('/download/ticket').set('Cookie', `access_token=${session(MEMBER)}`)).status).toBe(401);
            expect((await http().get(`/download/ticket?dlt=${res.body.ticket}`)).status).toBe(403);
        });

        it('lets a ticket stand in for the header, as the ticket user, and keeps it out of the handler and the log', async () => {
            const ticket = await ticketFor(MEMBER);
            logSpy.mockClear();
            const res = await http().get(fileUrl(A_SINGLE, `&nMasterid=${STRANGER}&dlt=${ticket}`));
            expect(res.status).toBe(200);
            expect(res.body.streamed).toEqual({ cPath: A_SINGLE, cFilename: 'Exhibit 1.pdf', v: '1695000000000', nMasterid: MEMBER });
            expect(JSON.stringify(logSpy.mock.calls)).not.toContain(ticket);
        });

        it("accepts a ticket the download app issued (same key), since the frontend may ask either app", async () => {
            const ticket = issueDownloadTicket(SECRET, { userId: MEMBER, broweserId: BROWSERS[MEMBER].id });
            expect((await http().get(fileUrl(A_SINGLE, `&dlt=${ticket}`))).status).toBe(200);
        });

        it('refuses a bad ticket, a session token passed as one, and a ticket whose session was replaced', async () => {
            const ticket = await ticketFor(MEMBER);
            for (const bad of [session(MEMBER), 'not-a-ticket', `${ticket}x`]) {
                expect((await http().get(fileUrl(A_SINGLE, `&dlt=${encodeURIComponent(bad)}`))).status).toBe(401);
            }
            rds.getValue.mockResolvedValueOnce(JSON.stringify({ id: 'another-browser', a: false }));
            expect((await http().get(fileUrl(A_SINGLE, `&dlt=${ticket}`))).status).toBe(401);
            expect(exportService.downloadFile).not.toHaveBeenCalled();
        });
    });

    describe('GET /download only serves exports of a case the caller may read', () => {
        it('serves the creator every export file they made, in each recorded shape', async () => {
            for (const [user, cPath] of [[MEMBER, A_SINGLE], [MEMBER, A_PAGED], [COLLEAGUE, A_MERGED], [MEMBER, A_LEGACY_ED], [MEMBER, A_LEGACY_EX]]) {
                const res = await http().get(fileUrl(cPath)).set(bearer(user));
                expect({ cPath, status: res.status }).toEqual({ cPath, status: 200 });
                expect(res.body.streamed.cPath).toBe(cPath);
            }
        });

        it("D9 (X4): refuses another member's marked PDF of the same case (it carries their private marks)", async () => {
            // The read rule names the export's creator (the fake below mirrors it; the isolated-stack e2e runs the SQL).
            expect(EXPORT_KEY_ACCESS_SQL.replace(/\s+/g, ' ')).toContain('x."nUserid" = $1::uuid');
            for (const [user, cPath] of [[MEMBER, A_MERGED], [COLLEAGUE, A_SINGLE], [COLLEAGUE, SHARED]]) {
                const res = await http().get(fileUrl(cPath)).set(bearer(user));
                expect({ user, cPath, status: res.status }).toEqual({ user, cPath, status: 403 });
            }
            expect(exportService.downloadFile).not.toHaveBeenCalled();
        });

        it("refuses another case's export, and a path no export recorded", async () => {
            const unrecorded = ['export/ed5c0de5c0-de5c-4de5-8de5-c0de5c0de5c0/indx.pdf', 'export/ed988/modified.pdf'];
            for (const cPath of [B_SINGLE, ...unrecorded]) {
                const res = await http().get(fileUrl(cPath)).set(bearer(MEMBER));
                expect({ cPath, status: res.status }).toEqual({ cPath, status: 403 });
            }
            for (const cPath of unrecorded) expect((await http().get(fileUrl(cPath)).set(bearer(ADMIN))).status).toBe(403);
            expect(exportService.downloadFile).not.toHaveBeenCalled();
        });

        it('refuses anything outside export/e[dx]<id>/<file>, to members and admins, before any lookup', async () => {
            const keys = [
                '../.env.production', '../../etc/passwd', '/etc/passwd', 'export/../.env.production',
                `export/ed5c0de5c0-de5c-4de5-8de5-c0de5c0de5c0/../../../.env.production`, 'export/ed987/..', 'export/ed987/.',
                'export/ed987\\modified.pdf', 'export/ed987/sub/modified.pdf', 'export/ed987/modified.pdf\u0000.txt',
                'export/ed987/a\r\nb.pdf', '/export/ed987/modified.pdf', 'export//ed987/modified.pdf', 'export/ed0987/modified.pdf',
                'export/ed-1/modified.pdf', 'export/xx987/modified.pdf', 'EXPORT/ed987/modified.pdf', 'doc/case1131/dc_1.pdf',
                'fonts/Roboto/Roboto-Regular.ttf', 'pythons/export/exportfile.py', '',
            ];
            for (const user of [MEMBER, ADMIN]) {
                for (const cPath of keys) {
                    const res = await http().get(fileUrl(cPath)).set(bearer(user));
                    expect({ user, cPath, status: res.status }).toEqual({ user, cPath, status: 403 });
                }
            }
            expect(exportService.downloadFile).not.toHaveBeenCalled();
            expect(rowQuery).not.toHaveBeenCalled();
        });

        it('serves a global admin any recorded export', async () => {
            for (const cPath of [A_SINGLE, B_SINGLE]) expect((await http().get(fileUrl(cPath)).set(bearer(ADMIN))).status).toBe(200);
        });

        it('answers 500 and opens nothing when the access lookup fails', async () => {
            rowQuery.mockResolvedValueOnce({ success: false, error: 'db down' } as any);
            expect((await http().get(fileUrl(A_SINGLE)).set(bearer(MEMBER))).status).toBe(500);
            expect(exportService.downloadFile).not.toHaveBeenCalled();
        });
    });

    describe('export-file: an export is made of the caller\'s case, and only its creator re-runs it', () => {
        it('exportwithannot: a member exports documents of their own case', async () => {
            for (const jFiles of [[DOC_A], []]) {
                const res = await http().post('/export-file/exportwithannot').set(bearer(MEMBER)).send(annotBody(CASE_A, jFiles));
                expect({ jFiles, status: res.status }).toEqual({ jFiles, status: 201 });
            }
            expect(exportFileService.exportWithannot).toHaveBeenCalledWith(expect.objectContaining({ nCaseid: CASE_A, nMasterid: MEMBER }));
        });

        it("exportwithannot: refuses another case, another case's document under the caller's case, and no case", async () => {
            for (const [nCaseid, jFiles] of [[CASE_B, [DOC_B]], [CASE_A, [DOC_B]], [CASE_A, [DOC_A, DOC_B]], [undefined, [DOC_A]]] as const) {
                const res = await http().post('/export-file/exportwithannot').set(bearer(MEMBER)).send(annotBody(nCaseid, [...jFiles]));
                expect({ nCaseid, jFiles, status: res.status }).toEqual({ nCaseid, jFiles, status: 403 });
            }
            // An admin may export any case, but still only that case's documents.
            expect((await http().post('/export-file/exportwithannot').set(bearer(ADMIN)).send(annotBody(CASE_B, [DOC_B]))).status).toBe(201);
            expect((await http().post('/export-file/exportwithannot').set(bearer(ADMIN)).send(annotBody(CASE_B, [DOC_A]))).status).toBe(403);
            expect(exportFileService.exportWithannot).toHaveBeenCalledTimes(1);
        });

        it("exportwithannot: refuses another case's document spelled the way ::uuid still reads it, instead of skipping it", async () => {
            // et_export_insert_data_1 casts each jFiles entry with ::uuid, which also takes braces, upper
            // case and missing hyphens; the download app's reading (canonical ids only) skipped those, so
            // the document went into the export unchecked.
            const spellings = [`{${DOC_B}}`, DOC_B.replace(/-/g, ''), `{${DOC_B.toUpperCase().replace(/-/g, '')}}`, 'not-a-uuid', ''];
            for (const odd of spellings) {
                const res = await http().post('/export-file/exportwithannot').set(bearer(MEMBER)).send(annotBody(CASE_A, [DOC_A, odd]));
                expect({ odd, status: res.status }).toEqual({ odd, status: 403 });
            }
            expect(exportFileService.exportWithannot).not.toHaveBeenCalled();
            // The canonical id in upper case is the same document to both readings, so it is checked, not refused.
            expect((await http().post('/export-file/exportwithannot').set(bearer(MEMBER)).send(annotBody(CASE_A, [DOC_A.toUpperCase()]))).status).toBe(201);
            expect((await http().post('/export-file/exportwithannot').set(bearer(MEMBER)).send(annotBody(CASE_A, [DOC_B.toUpperCase()]))).status).toBe(403);
        });

        it('retryexport: the creator re-runs their export; a colleague, a stranger and an admin cannot', async () => {
            expect((await http().post('/export-file/retryexport').set(bearer(MEMBER)).send({ nExportid: EXP_A1 })).status).toBe(201);
            expect(exportFileService.startExportProcess).toHaveBeenCalledWith(expect.objectContaining({ nExportid: EXP_A1, nMasterid: MEMBER }));
            exportFileService.startExportProcess.mockClear();
            for (const user of [COLLEAGUE, STRANGER, ADMIN]) {
                const res = await http().post('/export-file/retryexport').set(bearer(user)).send({ nExportid: EXP_A1 });
                expect({ user, status: res.status }).toEqual({ user, status: 403 });
            }
            expect((await http().post('/export-file/retryexport').set(bearer(MEMBER)).send({ nExportid: EXP_A2 })).status).toBe(403);
            expect(exportFileService.startExportProcess).not.toHaveBeenCalled();
        });

        it('retryexport: the legacy form-encoded body (HttpParams) still works for the creator', async () => {
            const res = await http().post('/export-file/retryexport').set(bearer(MEMBER)).type('form').send(`nExportid=${EXP_A1}`);
            expect(res.status).toBe(201);
            expect(res.body).toEqual({ msg: 1, value: 'Export in Process', nExportid: EXP_A1 });
        });

        it('startexportfile: refuses an id that names no export of the caller (its DTO turns ids into numbers)', async () => {
            for (const id of ['5', '12345678-1234-4234-8234-123456789012']) {
                const res = await http().get(`/export-file/startexportfile?nExportid=${id}`).set(bearer(MEMBER));
                expect({ id, status: res.status }).toEqual({ id, status: 403 });
            }
            expect(exportFileService.startExportProcess).not.toHaveBeenCalled();
        });
    });

    describe('data/export: only a member (or an admin) exports a case', () => {
        const body = (nCaseid: string) => ({ nCaseid, cType: 'doclinks', cFormat: 'xlsx' });

        it('serves a member their case and an admin any case', async () => {
            expect((await http().post('/data/export').set(bearer(MEMBER)).send(body(CASE_A))).status).toBe(201);
            expect((await http().post('/data/export').set(bearer(ADMIN)).send(body(CASE_B))).status).toBe(201);
            expect(dataExportService.createExport).toHaveBeenCalledWith(expect.objectContaining({ nCaseid: CASE_A, nMasterid: MEMBER }));
        });

        it('refuses another case', async () => {
            expect((await http().post('/data/export').set(bearer(STRANGER)).send(body(CASE_A))).status).toBe(403);
            expect(dataExportService.createExport).not.toHaveBeenCalled();
        });

        it('data/regenerate: the creator re-runs it while still a member (or an admin); not once off the case', async () => {
            // The re-run reads the case's data afresh; et_output_data_export_get only checks the creator.
            expect((await http().post('/data/regenerate').set(bearer(MEMBER)).send({ nExportid: DX_A })).status).toBe(201);
            expect((await http().post('/data/regenerate').set(bearer(ADMIN)).send({ nExportid: DX_ADMIN })).status).toBe(201);
            expect(dataExportService.regenerate).toHaveBeenCalledWith(expect.objectContaining({ nExportid: DX_A, nMasterid: MEMBER }));
            dataExportService.regenerate.mockClear();
            for (const [user, nExportid] of [[MEMBER, DX_LEFT], [COLLEAGUE, DX_A], [STRANGER, DX_A], [ADMIN, DX_A]]) {
                const res = await http().post('/data/regenerate').set(bearer(user)).send({ nExportid });
                expect({ user, nExportid, status: res.status }).toEqual({ user, nExportid, status: 403 });
            }
            expect(dataExportService.regenerate).not.toHaveBeenCalled();
        });

        it('data/url: hands only the export\'s creator (still a member of its case, or an admin) a URL; refuses anyone else and mints none (X8)', async () => {
            expect((await http().get('/data/url').query({ nExportid: DX_A }).set(bearer(MEMBER))).status).toBe(200);
            expect((await http().get('/data/url').query({ nExportid: DX_ADMIN }).set(bearer(ADMIN))).status).toBe(200);
            expect(dataExportService.getUrl).toHaveBeenCalledWith(expect.objectContaining({ nExportid: DX_A, nMasterid: MEMBER }));
            dataExportService.getUrl.mockClear();
            // COLLEAGUE is on DX_A's case and ADMIN may read every case, but neither made DX_A: a 403 here, not the
            // service's 500 "Export not found" (et_output_data_export_get matches the creator only).
            for (const [user, nExportid] of [[MEMBER, DX_LEFT], [STRANGER, DX_A], [COLLEAGUE, DX_A], [ADMIN, DX_A], [MEMBER, 'dddddddd-dddd-4ddd-8ddd-dddddddddddd']]) {
                const res = await http().get('/data/url').query({ nExportid }).set(bearer(user));
                expect({ user, nExportid, status: res.status }).toEqual({ user, nExportid, status: 403 });
            }
            expect(dataExportService.getUrl).not.toHaveBeenCalled();
        });

        it('DATA_EXPORT_READ_ACCESS_SQL asks for the creator, as the re-run rule does (X8)', () => {
            expect(DATA_EXPORT_READ_ACCESS_SQL).toMatch(/o\."nCreateId" = \$1::uuid/);
        });
    });

    describe('Export / Download (ED): denied and switched on, every export route refuses', () => {
        const ED_TEXT = 'You do not have permission to export or download from this case.';
        /** The export routes MEMBER may use in CASE_A today. */
        const ED_CALLS: Array<[string, () => request.Test]> = [
            ['GET /download', () => http().get(fileUrl(A_SINGLE)).set(bearer(MEMBER))],
            ['POST /export-file/exportwithannot', () => http().post('/export-file/exportwithannot').set(bearer(MEMBER)).send(annotBody(CASE_A, [DOC_A]))],
            ['POST /export-file/retryexport', () => http().post('/export-file/retryexport').set(bearer(MEMBER)).send({ nExportid: EXP_A1 })],
            ['POST /data/export', () => http().post('/data/export').set(bearer(MEMBER)).send({ nCaseid: CASE_A, cType: 'doclinks', cFormat: 'xlsx' })],
            ['POST /data/regenerate', () => http().post('/data/regenerate').set(bearer(MEMBER)).send({ nExportid: DX_A })],
            ['GET /data/url', () => http().get('/data/url').query({ nExportid: DX_A }).set(bearer(MEMBER))],
        ];
        const work = () => exportService.downloadFile.mock.calls.length + exportFileService.exportWithannot.mock.calls.length
            + exportFileService.startExportProcess.mock.calls.length + dataExportService.createExport.mock.calls.length
            + dataExportService.regenerate.mock.calls.length + dataExportService.getUrl.mock.calls.length;

        afterEach(() => {
            edDenied.clear();
            edSwitch.on = false;
        });

        it('refuses MEMBER with 403 and the owner sentence on every route, and starts no work', async () => {
            edDenied.add(`${MEMBER}|${CASE_A}`);
            edSwitch.on = true;
            for (const [name, call] of ED_CALLS) {
                const res = await call();
                expect({ name, status: res.status }).toEqual({ name, status: 403 });
                expect(JSON.stringify(res.body)).toContain(ED_TEXT);
            }
            expect(work()).toBe(0);
            for (const args of executeRef.mock.calls) expect(args).toEqual(['pm_get_user_permission', { nCaseid: CASE_A, nMasterid: MEMBER }]);
            expect(executeRef).toHaveBeenCalledTimes(ED_CALLS.length);
        });

        it('works exactly as today with the switch off, or with ED not denied', async () => {
            edDenied.add(`${MEMBER}|${CASE_A}`);
            for (const [name, call] of ED_CALLS) expect({ name, ok: (await call()).status < 300 }).toEqual({ name, ok: true });
            edDenied.clear();
            edSwitch.on = true;
            for (const [name, call] of ED_CALLS) expect({ name, ok: (await call()).status < 300 }).toEqual({ name, ok: true });
            // exportwithannot also starts its export process: 7 pieces of work per round.
            expect(work()).toBe(2 * (ED_CALLS.length + 1));
        });

        it('never refuses a global admin', async () => {
            edSwitch.on = true;
            expect((await http().get(fileUrl(B_SINGLE)).set(bearer(ADMIN))).status).toBe(200);
            expect((await http().post('/data/export').set(bearer(ADMIN)).send({ nCaseid: CASE_B, cType: 'doclinks', cFormat: 'xlsx' })).status).toBe(201);
            expect((await http().get('/data/url').query({ nExportid: DX_ADMIN }).set(bearer(ADMIN))).status).toBe(200);
        });

        it("gives a non-member today's answer, without reading the permission", async () => {
            edDenied.add(`${STRANGER}|${CASE_A}`);
            edSwitch.on = true;
            for (const res of [await http().get(fileUrl(A_SINGLE)).set(bearer(STRANGER)),
                await http().post('/data/export').set(bearer(STRANGER)).send({ nCaseid: CASE_A, cType: 'doclinks', cFormat: 'xlsx' }),
                await http().post('/export-file/retryexport').set(bearer(STRANGER)).send({ nExportid: EXP_A1 })]) {
                expect(res.status).toBe(403);
                expect(JSON.stringify(res.body)).not.toContain(ED_TEXT);
            }
            expect(executeRef).not.toHaveBeenCalled();
            expect(work()).toBe(0);
        });

        it('a file recorded by exports of two of the caller\'s cases: served if one case allows ED, refused if none does', async () => {
            edSwitch.on = true;
            edDenied.add(`${MEMBER}|${CASE_A}`);
            expect((await http().get(fileUrl(SHARED)).set(bearer(MEMBER))).status).toBe(200);
            edDenied.clear();
            edDenied.add(`${MEMBER}|${CASE_C}`);
            expect((await http().get(fileUrl(SHARED)).set(bearer(MEMBER))).status).toBe(200);
            edDenied.add(`${MEMBER}|${CASE_A}`);
            const res = await http().get(fileUrl(SHARED)).set(bearer(MEMBER));
            expect(res.status).toBe(403);
            expect(JSON.stringify(res.body)).toContain(ED_TEXT);
            expect(exportService.downloadFile).toHaveBeenCalledTimes(2);
        });

        it('fails closed (503) when the export-file gate answers a member with no case and no admin flag', async () => {
            edSwitch.on = true;
            rowQuery.mockResolvedValueOnce({ success: true, data: [{ bAllowed: true, bAdmin: false, aCases: [] }] } as any);
            expect((await http().get(fileUrl(A_SINGLE)).set(bearer(MEMBER))).status).toBe(503);
            expect(exportService.downloadFile).not.toHaveBeenCalled();
        });

        it('order: an ended member who is also ED-denied gets the "access ended" answer, not the ED 403', async () => {
            const saved = process.env.CASE_ACCESS_ENFORCE;
            process.env.CASE_ACCESS_ENFORCE = 'true';
            gate.check.mockImplementation(async () => ({ kind: 'ended', nCaseid: CASE_A }));
            edDenied.add(`${MEMBER}|${CASE_A}`);
            edSwitch.on = true;
            try {
                for (const [name, call] of ED_CALLS) {
                    const res = await call();
                    expect({ name, status: res.status }).toEqual({ name, status: 403 });
                    expect({ name, cCode: JSON.parse(res.body.detailedError ?? '{}').cCode }).toEqual({ name, cCode: 'case_access_ended' });
                }
                expect(executeRef).not.toHaveBeenCalled();
                expect(work()).toBe(0);
            } finally {
                gate.check.mockImplementation(async () => ({ kind: 'pass' }));
                if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
            }
        });
        it('refuses with 503 and starts no work when the permission read fails', async () => {
            for (const [name, call] of ED_CALLS) {
                executeRef.mockResolvedValueOnce({ success: false, error: 'db down' } as any);
                const res = await call();
                expect({ name, status: res.status }).toEqual({ name, status: 503 });
            }
            expect(work()).toBe(0);
        });
    });
    describe('Exports and outputs keys (card 9): each route asks its key in the case it reaches', () => {
        const off = (user: string, c: string, key: string) => keysOff.add(`${user}|${c}|${key}`);
        const refusedWith = (res: request.Response, key: string, what: string) => {
            expect({ what, status: res.status }).toEqual({ what, status: 403 });
            expect({ what, body: JSON.parse(res.body.detailedError ?? '{}') })
                .toEqual({ what, body: { msg: -1, value: EXP_DENIED[key as keyof typeof EXP_DENIED], message: EXP_DENIED[key as keyof typeof EXP_DENIED], cCode: 'permission_denied', cKey: key } });
        };
        const dataExport = (user: string, cType: string, nCaseid = CASE_A) => http().post('/data/export').set(bearer(user)).send({ nCaseid, cType, cFormat: 'xlsx' });

        afterEach(() => {
            keysOff.clear();
            keyDown.on = false;
            edDenied.clear();
            edSwitch.on = false;
        });

        it('data/export asks the key of its type, full_workspace both data keys; nothing is queued when one is off', async () => {
            off(MEMBER, CASE_A, EXP.FACTS);
            for (const cType of ['facts', 'qfacts', 'doclinks', 'full_workspace']) refusedWith(await dataExport(MEMBER, cType), EXP.FACTS, cType);
            expect((await dataExport(MEMBER, 'tags')).status).toBe(201);
            keysOff.clear();
            off(MEMBER, CASE_A, EXP.TAGS_TASKS);
            for (const cType of ['tags', 'tasks', 'full_workspace']) refusedWith(await dataExport(MEMBER, cType), EXP.TAGS_TASKS, cType);
            expect((await dataExport(MEMBER, 'facts')).status).toBe(201);
            keysOff.clear();
            off(MEMBER, CASE_A, EXP.MASTER_INDEX);
            off(MEMBER, CASE_A, EXP.TRANSCRIPT_INDEX);
            refusedWith(await dataExport(MEMBER, 'evidence_index'), EXP.MASTER_INDEX, 'evidence_index');
            refusedWith(await dataExport(MEMBER, 'transcript_index'), EXP.TRANSCRIPT_INDEX, 'transcript_index');
            expect(dataExportService.createExport).toHaveBeenCalledTimes(2);
            // The key is the caller's: off for MEMBER says nothing about COLLEAGUE in the same case.
            expect((await dataExport(COLLEAGUE, 'evidence_index')).status).toBe(201);
        });

        it('data/list asks Open Outputs in the case it names', async () => {
            off(MEMBER, CASE_A, EXP.OPEN);
            refusedWith(await http().get('/data/list').query({ nCaseid: CASE_A }).set(bearer(MEMBER)), EXP.OPEN, 'list');
            expect(dataExportService.list).not.toHaveBeenCalled();
            expect((await http().get('/data/list').query({ nCaseid: CASE_A }).set(bearer(COLLEAGUE))).status).toBe(200);
        });

        it("data/url asks Download outputs in the export's stored case", async () => {
            off(MEMBER, CASE_A, EXP.DOWNLOAD);
            refusedWith(await http().get('/data/url').query({ nExportid: DX_A }).set(bearer(MEMBER)), EXP.DOWNLOAD, 'url');
            expect(dataExportService.getUrl).not.toHaveBeenCalled();
        });

        it("data/regenerate asks Regenerate outputs and the stored export's type key (a re-run reads the data afresh)", async () => {
            off(MEMBER, CASE_A, EXP.REGENERATE);
            refusedWith(await http().post('/data/regenerate').set(bearer(MEMBER)).send({ nExportid: DX_A }), EXP.REGENERATE, 'regenerate');
            keysOff.clear();
            off(MEMBER, CASE_A, EXP.FACTS); // DX_A is a DocLinks export
            refusedWith(await http().post('/data/regenerate').set(bearer(MEMBER)).send({ nExportid: DX_A }), EXP.FACTS, 'regenerate type');
            expect(dataExportService.regenerate).not.toHaveBeenCalled();
            keysOff.clear();
            expect((await http().post('/data/regenerate').set(bearer(MEMBER)).send({ nExportid: DX_A })).status).toBe(201);
        });

        it('data/delete asks Delete outputs in the stored case; an id that names no export is left to the service', async () => {
            off(MEMBER, CASE_A, EXP.DELETE);
            refusedWith(await http().post('/data/delete').set(bearer(MEMBER)).send({ nExportid: DX_A }), EXP.DELETE, 'delete');
            expect(dataExportService.deleteExport).not.toHaveBeenCalled();
            expect((await http().post('/data/delete').set(bearer(MEMBER)).send({ nExportid: 'dddddddd-dddd-4ddd-8ddd-dddddddddddd' })).status).toBe(201);
            keysOff.clear();
            expect((await http().post('/data/delete').set(bearer(MEMBER)).send({ nExportid: DX_A })).status).toBe(201);
            expect(dataExportService.deleteExport).toHaveBeenCalledTimes(2);
        });

        it('exportwithannot asks Export PDFs with marks; retryexport and startexportfile ask Regenerate and marked PDF', async () => {
            off(MEMBER, CASE_A, EXP.MARKED_PDF);
            refusedWith(await http().post('/export-file/exportwithannot').set(bearer(MEMBER)).send(annotBody(CASE_A, [DOC_A])), EXP.MARKED_PDF, 'annot');
            refusedWith(await http().post('/export-file/retryexport').set(bearer(MEMBER)).send({ nExportid: EXP_A1 }), EXP.MARKED_PDF, 'retry');
            keysOff.clear();
            off(MEMBER, CASE_A, EXP.REGENERATE);
            refusedWith(await http().post('/export-file/retryexport').set(bearer(MEMBER)).send({ nExportid: EXP_A1 }), EXP.REGENERATE, 'retry');
            // startexportfile asks the same keys; its DTO turns every uuid id into NaN (400 before any gate), see above.
            expect(exportFileService.exportWithannot).not.toHaveBeenCalled();
            expect(exportFileService.startExportProcess).not.toHaveBeenCalled();
        });

        it('GET /download asks Download outputs; a file of two cases is served when one of them allows it', async () => {
            off(MEMBER, CASE_A, EXP.DOWNLOAD);
            refusedWith(await http().get(fileUrl(A_SINGLE)).set(bearer(MEMBER)), EXP.DOWNLOAD, 'download');
            expect((await http().get(fileUrl(SHARED)).set(bearer(MEMBER))).status).toBe(200); // CASE_C allows it
            off(MEMBER, CASE_C, EXP.DOWNLOAD);
            refusedWith(await http().get(fileUrl(SHARED)).set(bearer(MEMBER)), EXP.DOWNLOAD, 'download shared');
            expect(exportService.downloadFile).toHaveBeenCalledTimes(1);
        });

        it('ED is asked first (its sentence); a key read that fails is 503 and starts no work', async () => {
            edDenied.add(`${MEMBER}|${CASE_A}`);
            edSwitch.on = true;
            off(MEMBER, CASE_A, EXP.FACTS);
            const ed = await dataExport(MEMBER, 'facts');
            expect(ed.status).toBe(403);
            expect(JSON.stringify(ed.body)).toContain('You do not have permission to export or download from this case.');
            edDenied.clear();
            keyDown.on = true;
            expect((await dataExport(MEMBER, 'facts')).status).toBe(503);
            expect((await http().get(fileUrl(A_SINGLE)).set(bearer(MEMBER))).status).toBe(503);
            expect((await http().post('/data/delete').set(bearer(MEMBER)).send({ nExportid: DX_A })).status).toBe(503);
            expect(dataExportService.createExport).not.toHaveBeenCalled();
            expect(exportService.downloadFile).not.toHaveBeenCalled();
            expect(dataExportService.deleteExport).not.toHaveBeenCalled();
        });

        it('a global admin is never refused by a key', async () => {
            for (const key of Object.values(EXP)) { off(ADMIN, CASE_A, key); off(ADMIN, CASE_B, key); }
            expect((await dataExport(ADMIN, 'full_workspace', CASE_B)).status).toBe(201);
            expect((await http().get(fileUrl(B_SINGLE)).set(bearer(ADMIN))).status).toBe(200);
            expect((await http().post('/data/regenerate').set(bearer(ADMIN)).send({ nExportid: DX_ADMIN })).status).toBe(201);
        });

        it("a person with no active team row in the case keeps today's rule (data/list, data/delete: not asked)", async () => {
            off(STRANGER, CASE_A, EXP.OPEN);
            expect((await http().get('/data/list').query({ nCaseid: CASE_A }).set(bearer(STRANGER))).status).toBe(200);
        });
    });
    describe('per-case access limit (switch on, the gate says the caller access has ended)', () => {
        const saved = process.env.CASE_ACCESS_ENFORCE;
        beforeEach(() => { process.env.CASE_ACCESS_ENFORCE = 'true'; gate.check.mockImplementation(async () => ({ kind: 'ended', nCaseid: CASE_A })); });
        afterEach(() => {
            gate.check.mockImplementation(async () => ({ kind: 'pass' }));
            if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
        });

        it('GET /download: an ended member gets the 403 body and the file is never opened', async () => {
            const res = await http().get(fileUrl(A_SINGLE)).set(bearer(MEMBER));
            expect(res.status).toBe(403);
            // The app's HttpErrorFilter wraps the exception body: it travels as JSON text in detailedError.
            expect(res.body).toMatchObject({ statusCode: 403, message: 'Your access to this case has ended.' });
            expect(JSON.parse(res.body.detailedError)).toEqual({ message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: CASE_A });
            expect(exportService.downloadFile).not.toHaveBeenCalled();
        });

        it('an admin is not asked and is served; with the switch off an ended member is served', async () => {
            const res = await http().get(fileUrl(A_SINGLE)).set(bearer(ADMIN));
            expect(res.status).toBe(200);
            expect(gate.check).not.toHaveBeenCalled();
            delete process.env.CASE_ACCESS_ENFORCE;
            expect((await http().get(fileUrl(A_SINGLE)).set(bearer(MEMBER))).status).toBe(200);
            expect(gate.check).not.toHaveBeenCalled();
        });
    });
});

@Module({
    controllers: Reflect.getMetadata('controllers', ExportModule),
    providers: [...Reflect.getMetadata('providers', HarnessModule), { provide: APP_INTERCEPTOR, useClass: CaseAccessInterceptor }],
})
class InterceptedHarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (ExportModule.prototype as any).configure?.call(this, consumer);
    }
}

describe('export app: a person whose access has not ended (switch on, the gate answers pass)', () => {
    let app: INestApplication;
    const saved = process.env.CASE_ACCESS_ENFORCE;
    beforeAll(async () => {
        jest.spyOn(console, 'log').mockImplementation(() => undefined);
        jest.spyOn(console, 'error').mockImplementation(() => undefined);
        const moduleRef = await Test.createTestingModule({ imports: [HarnessModule] }).compile();
        app = moduleRef.createNestApplication({ logger: false });
        app.use(cookieParser());
        app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
        app.useGlobalFilters(new HttpErrorFilter());
        await app.init();
    });
    afterAll(async () => { await app?.close(); jest.restoreAllMocks(); });
    beforeEach(() => { jest.clearAllMocks(); process.env.CASE_ACCESS_ENFORCE = 'true'; gate.check.mockImplementation(async () => ({ kind: 'pass' })); });
    afterEach(() => { if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved; });

    it('GET /download: a non-admin member is served, and the gate was asked', async () => {
        const res = await request(app.getHttpServer()).get(fileUrl(A_SINGLE)).set(bearer(MEMBER));
        expect(res.status).toBe(200);
        expect(gate.check).toHaveBeenCalled();
        expect(exportService.downloadFile).toHaveBeenCalledTimes(1);
    });
});

describe('export app: CaseAccessInterceptor registered as in the app module (switch on)', () => {
    let app: INestApplication;
    const saved = process.env.CASE_ACCESS_ENFORCE;
    beforeAll(async () => {
        jest.spyOn(console, 'log').mockImplementation(() => undefined);
        jest.spyOn(console, 'error').mockImplementation(() => undefined);
        jest.spyOn(console, 'warn').mockImplementation(() => undefined);
        const moduleRef = await Test.createTestingModule({ imports: [InterceptedHarnessModule] }).compile();
        app = moduleRef.createNestApplication({ logger: false });
        app.use(cookieParser());
        app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
        app.useGlobalFilters(new HttpErrorFilter());
        await app.init();
    });
    afterAll(async () => { await app?.close(); jest.restoreAllMocks(); });
    beforeEach(() => { jest.clearAllMocks(); process.env.CASE_ACCESS_ENFORCE = 'true'; });
    afterEach(() => {
        gate.check.mockImplementation(async () => ({ kind: 'pass' }));
        if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    });
    const send = () => request(app.getHttpServer()).post('/export-file/exportwithannot').set(bearer(MEMBER)).send(annotBody(CASE_A, [DOC_A]));

    it('ended: the interceptor answers the 403 wire body before the handler or any helper query runs', async () => {
        gate.check.mockImplementation(async () => ({ kind: 'ended', nCaseid: CASE_A }));
        const res = await send();
        expect(res.status).toBe(403);
        expect(res.body).toMatchObject({ statusCode: 403, message: 'Your access to this case has ended.' });
        expect(JSON.parse(res.body.detailedError)).toEqual({ message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: CASE_A });
        expect(exportFileService.exportWithannot).not.toHaveBeenCalled();
        expect(rowQuery).not.toHaveBeenCalled();
    });

    it('pass: the handler runs', async () => {
        gate.check.mockImplementation(async () => ({ kind: 'pass' }));
        const res = await send();
        expect(res.status).toBe(201);
        expect(gate.check).toHaveBeenCalled();
        expect(exportFileService.exportWithannot).toHaveBeenCalledTimes(1);
    });
});
