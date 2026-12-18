import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { getQueueToken } from '@nestjs/bull';
import { MulterModule } from '@nestjs/platform-express';
import { Test } from '@nestjs/testing';
import * as cookieParser from 'cookie-parser';
import * as fs from 'fs';
import * as jwt from 'jsonwebtoken';
import * as os from 'os';
import * as path from 'path';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { LogService } from '@app/global/utility/log/log.service';
import { UploadModule } from './upload.module';
import { UploadService } from './upload.service';
import { ChunksUploadService } from './services/chunks-upload/chunks-upload.service';
import { UtilityService } from './services/utility/utility.service';
import { QueueManageService } from './services/queue-manage/queue-manage.service';
import { ExportsService } from './services/exports/exports.service';
import { ConvertService } from './services/convert/convert.service';
import { EmailService } from './services/convert/email/email.service';
import { OcrService } from './services/ocr/ocr.service';
import { ProfileService } from './services/profile/profile.service';
import { HelpcenterService } from './services/helpcenter/helpcenter.service';
import { filecopyService } from './services/filecopy/filecopy.service';
import { withActiveAccountCache } from '@app/global/middleware/account-status.testing';
import { UploadCancelService } from './services/upload-records/upload-cancel.service';
import { UploadLoadFileService } from './services/upload-records/upload-load-file.service';
import { UploadCleanerDryRunService } from './services/upload-cleaner/upload-cleaner.dry-run.service';
import { UploadLoadFileOriginalService } from './services/upload-records/upload-load-file-original.service';
import { UPLOAD_JOB_CASES_SQL, UPLOAD_JOBS_ACCESS_SQL } from './auth/upload-access';
import { CASE_KEY_DENIED, CASE_KEY_SQL, DOCS_SERVICE_KEYS, VIEW_CASE_KEY } from '@app/global/utility/module-permission/case-keys';

// Phase 8 of the upload hardening: who may act on which case, image types, the multipart nMasterid,
// and identifiers named like Object members. Same harness as upload.security.spec.ts: a real Nest HTTP
// app from UploadModule's own controllers, multer registration and configure(), with the real chunk,
// profile and help-centre services; Postgres is a small model of the case rule (who is an active
// member or a global admin, which case each id belongs to), Redis a Map. Each test runs in an empty
// temp working directory, so "nothing was written" is a walk of the whole tree.

const SECRET = 'upload-case-access-secret';
const MEMBER = '11111111-1111-4111-8111-111111111111';   // active member of CASE
const MEMBER2 = '22222222-2222-4222-8222-222222222222';  // active member of CASE
const OUTSIDER = '33333333-3333-4333-8333-333333333333'; // active member of OTHER_CASE only
const ADMIN = '44444444-4444-4444-8444-444444444444';    // global admin, on no team
const VICTIM = '55555555-5555-4555-8555-555555555555';
const OFF_ADMIN = '66666666-6666-4666-8666-666666666666'; // global admin, inactive account (UPLOAD_JOBS_ACCESS_SQL: not an admin)

const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const OTHER_CASE = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const id = (c: string, n: number) => `${c.slice(0, 8)}-0000-4000-8000-${String(n).padStart(12, '0')}`;
const SECTION = id(CASE, 1), BUNDLE = id(CASE, 2), DOC = id(CASE, 3), UPID = id(CASE, 4), UDID = id(CASE, 5);
const O_SECTION = id(OTHER_CASE, 1), O_BUNDLE = id(OTHER_CASE, 2), O_DOC = id(OTHER_CASE, 3), O_UPID = id(OTHER_CASE, 4), O_UDID = id(OTHER_CASE, 5);

const MEMBERS: Record<string, string[]> = { [CASE]: [MEMBER, MEMBER2], [OTHER_CASE]: [OUTSIDER] };
const CASE_OF: Record<string, string> = {
    [SECTION]: CASE, [BUNDLE]: CASE, [DOC]: CASE, [UPID]: CASE, [UDID]: CASE,
    [O_SECTION]: OTHER_CASE, [O_BUNDLE]: OTHER_CASE, [O_DOC]: OTHER_CASE, [O_UPID]: OTHER_CASE, [O_UDID]: OTHER_CASE,
};
const mayUse = (user: string, c: string) => user === ADMIN || (MEMBERS[c] ?? []).includes(user);

/** The case rule as the SQL states it: 7 params = case + ids, 2 params = one document. */
const jobsLookup = { fail: false };
/** Documents card S2: et_my_case_allows answers ok for every key but those off for a user ('user|key'); a global admin always. */
const keys = { off: new Set<string>(), fail: false };
const rowQuery = jest.fn(async (sql: string, params: any[]) => {
    if (sql === CASE_KEY_SQL) {
        if (keys.fail) return { success: false, error: 'db down' };
        const [, user, key] = params as [string, string, string];
        return { success: true, data: [{ ok: user === ADMIN || !keys.off.has(`${user}|${key}`) }] };
    }
    if (sql === UPLOAD_JOBS_ACCESS_SQL) {
        // set-upload-status / upload-job: every upload job must exist, and be of a case the caller may use.
        if (jobsLookup.fail) return { success: false, error: 'db down' };
        const [user, ids] = params as [string, string[]];
        const cases = ids.map((x) => ([UPID, O_UPID].includes(x) ? CASE_OF[x] : null));
        return {
            success: true,
            data: [{
                bFound: cases.every(Boolean), bAdmin: user === ADMIN,
                bAllowed: user === ADMIN || cases.every((c) => !!c && (MEMBERS[c] ?? []).includes(user)),
                aCases: [...new Set(cases.filter(Boolean))],
            }],
        };
    }
    if (sql === UPLOAD_JOB_CASES_SQL) {
        // The access-limit release's rule (Task 20), kept beside SEC-U1's: the case of each upload job named.
        return { success: true, data: (params[0] as string[]).map((x) => ({ nUPid: x, nCaseid: [UPID, O_UPID].includes(x) ? CASE_OF[x] : null })) };
    }
    if (params.length === 7) {
        const [user, c, section, bundle, docs, uploads, rows] = params;
        const inCase = (x: string) => CASE_OF[x] === c;
        return {
            success: true,
            data: [{
                bCase: c in MEMBERS, bAllowed: mayUse(user, c),
                bSectionInCase: section == null || inCase(section), bBundleInCase: bundle == null || inCase(bundle),
                bDocumentsInCase: docs.every(inCase), bUploadsInCase: uploads.every(inCase), bUploadRowsInCase: rows.every(inCase),
            }],
        };
    }
    if (params.length === 1) return { success: true, data: [{ bAdmin: params[0] === ADMIN }] };
    if (params.length === 2) {
        const [user, doc] = params;
        return { success: true, data: [{ bAllowed: user === ADMIN || (!!CASE_OF[doc] && mayUse(user, CASE_OF[doc])) }] };
    }
    return { success: false, error: 'unexpected query' };
});

const redisValues = new Map<string, string>();
const chunkArrays = new Map<string, number[]>();
const rds = {
    getValue: jest.fn(withActiveAccountCache(async (key: string) => {
        const user = /^user\/(.+)$/.exec(key)?.[1];
        if (user) return JSON.stringify({ id: 'browser-1', a: user === ADMIN });
        return redisValues.get(key) ?? null;
    })),
    setValue: jest.fn(async (key: string, value: string) => { redisValues.set(key, value); }),
    deleteValue: jest.fn(async () => undefined),
    count: jest.fn(async () => 1),
    getMaxFromList: jest.fn(async () => NaN),
    getChunkObject: jest.fn(async () => ({ maxChunk: 10 })),
    setChunkObject: jest.fn(async () => undefined),
    getChunkArray: jest.fn(async (identifier: string) => [...(chunkArrays.get(identifier) ?? [])]),
    setChunkArray: jest.fn(async () => undefined),
    pushAndTrimList: jest.fn(async () => undefined),
    // SET NX EX, as Redis: true only for the first caller (complete-upload claims an upload once, P0-F2)
    setValueIfAbsent: jest.fn(async (key: string, value: string) => {
        if (redisValues.has(key)) return false;
        redisValues.set(key, value);
        return true;
    }),
    countInc: jest.fn(async () => 1),
    deleteChunks: jest.fn(async () => undefined),
};
const gate = { check: jest.fn(async (..._a: any[]): Promise<any> => ({ kind: 'pass' })) };
/** UL / UM as et_pm_get_user_permission answers them (denied codes per user|case, switched-on codes, a failing read). */
const perm = { denied: new Map<string, string[]>(), on: [] as string[], fail: false };
const db = {
    executeRef: jest.fn(async (fn?: string, p?: any): Promise<any> => {
        if (fn !== 'pm_get_user_permission') return { success: true, data: [[]] };
        if (perm.fail) return { success: false, error: 'db down' };
        return { success: true, data: [[{ msg: 1, jPermission: perm.denied.get(`${p.nMasterid}|${p.nCaseid}`) ?? null, jEnforced: perm.on }]] };
    }),
    rowQuery,
};
const queue = () => ({ on: jest.fn(), add: jest.fn(async () => ({ id: 1 })), clean: jest.fn(async () => []) });
const queues = { 'file-merge': queue(), 'sequence-file-merge': queue(), 'fileocr-process': queue(), convert: queue() };
const CONFIG: Record<string, string> = {
    JWT_SECRET: SECRET, ASSETS: './assets/', USER_PROFILE_PATH: 'profile/', HELPCENTER_FILE_PATH: 'helpcenter/', TICKET_FILE_PATH: 'ticket/',
};
const logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn(), report: jest.fn(), log: jest.fn() };
const s3 = { copyFile: jest.fn(async () => true) };
const exportsService = { generateExport: jest.fn(async () => ({ msg: 1 })), deleteFiles: jest.fn(async () => ({ msg: 1 })) };
const convertService = { fileConvert: jest.fn(async () => ({ msg: 1 })), convertfile_multi: jest.fn(async () => ({ msg: 1 })), getQueueLength: jest.fn(async () => 0) };
const emailService = { emailParse: jest.fn(async () => ({ msg: 1 })), getSignedUrl: jest.fn(async () => 'signed') };
const ocrService = { fileOcr: jest.fn(async () => ({ msg: 1 })), folderOcr: jest.fn(async () => ({ msg: 1 })) };

const multerImport = (Reflect.getMetadata('imports', UploadModule) as any[]).find((m) => m?.module === MulterModule);

@Module({
    imports: [multerImport],
    controllers: Reflect.getMetadata('controllers', UploadModule),
    providers: [
        UploadService, ChunksUploadService, ProfileService, HelpcenterService,
        { provide: ConfigService, useValue: { get: (key: string) => CONFIG[key] } },
        { provide: RedisDbService, useValue: rds },
        { provide: DbService, useValue: db },
        { provide: CaseAccessGateService, useValue: gate },
        { provide: LogService, useValue: logs },
        { provide: UtilityService, useValue: { emit: jest.fn(), getUploadUser: jest.fn(async () => []) } },
        { provide: QueueManageService, useValue: {} },
        { provide: UploadCancelService, useValue: { cancelRemaining: jest.fn() } },
        { provide: UploadLoadFileService, useValue: { register: jest.fn(), results: jest.fn() } },
        { provide: UploadCleanerDryRunService, useValue: { latestReport: jest.fn(async () => null), mode: jest.fn(() => 'off') } },
        { provide: UploadLoadFileOriginalService, useValue: { keep: jest.fn(), list: jest.fn(), download: jest.fn() } },
        { provide: filecopyService, useValue: s3 },
        { provide: ExportsService, useValue: exportsService },
        { provide: ConvertService, useValue: convertService },
        { provide: EmailService, useValue: emailService },
        { provide: OcrService, useValue: ocrService },
        ...Object.entries(queues).map(([name, value]) => ({ provide: getQueueToken(name), useValue: value })),
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (UploadModule.prototype as any).configure.call(this, consumer);
    }
}

const token = (user: string) => ({ Authorization: `Bearer ${jwt.sign({ userId: user, broweserId: 'browser-1' }, SECRET)}` });

function tree(root: string): string[] {
    const out: string[] = [];
    const walk = (dir: string) => {
        for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
            const full = path.join(dir, entry.name);
            out.push(path.relative(root, full).split(path.sep).join('/'));
            if (entry.isDirectory()) walk(full);
        }
    };
    walk(root);
    return out.sort();
}

const settle = async (done: () => boolean) => {
    for (let i = 0; i < 100 && !done(); i++) await new Promise((r) => setTimeout(r, 10));
};

const ROUTES = [['upload'], ['realtime-upload']] as const;
const ID = 'Exhibit 7 (final).pdf_7b1c2d3e-4f5a-4b6c-8d7e-9f0a1b2c3d4e';

describe('upload app: case rule, image types, token nMasterid, Object-named identifiers', () => {
    let app: INestApplication;
    let home: string;
    let work: string;
    const savedEnv: Record<string, string | undefined> = {};
    const http = () => request(app.getHttpServer());

    const statusQuery = (identifier: string, over: Record<string, string> = {}) =>
        ({ identifier, nUPid: UPID, nCaseid: CASE, cPath: `doc/case${CASE}/file_1.PDF`, cTotal: '2', ...over });
    const status = (route: string, user: string, query: Record<string, string>) =>
        http().get(`/${route}/status`).query(query).set(token(user));
    const chunk = (route: string, user: string, fields: Array<[string, string]>) => {
        const req = http().post(`/${route}/upload-chunk`).set(token(user));
        for (const [k, v] of fields) req.field(k, v);
        return req.attach('file', Buffer.from('chunk-bytes'), 'blob');
    };
    const completeBody = (identifier: string, over: Record<string, unknown> = {}) => ({
        identifier, nUPid: UPID, nUDid: UDID, nCaseid: CASE, nSectionid: SECTION, nBundleid: BUNDLE,
        name: 'file_1', filetype: 'PDF', cFilename: 'Exhibit 7.pdf', totalChunks: 2, filesize: 11, ...over,
    });
    const complete = (route: string, user: string, body: Record<string, unknown>) =>
        http().post(`/${route}/complete-upload`).set(token(user)).send(body);
    // Phase 1, item 4: an upload is completed from its parts on disk (completeBody's are 2 parts, 11 bytes).
    const hold = (identifier: string, ...texts: string[]) => {
        const dir = path.join('assets', 'upload-chunks', identifier);
        fs.mkdirSync(dir, { recursive: true });
        texts.forEach((t, n) => fs.writeFileSync(path.join(dir, String(n)), t));
    };
    const holdAll = (identifier: string) => hold(identifier, 'hello ', 'world');

    beforeAll(async () => {
        jest.spyOn(console, 'log').mockImplementation(() => undefined);
        jest.spyOn(console, 'error').mockImplementation(() => undefined);
        jest.spyOn(console, 'warn').mockImplementation(() => undefined);
        for (const k of ['ASSETS', 'USER_PROFILE_PATH', 'HELPCENTER_FILE_PATH', 'TICKET_FILE_PATH']) {
            savedEnv[k] = process.env[k];
            process.env[k] = CONFIG[k];
        }
        home = process.cwd();
        const moduleRef = await Test.createTestingModule({ imports: [HarnessModule] }).compile();
        app = moduleRef.createNestApplication({ logger: false });
        app.use(cookieParser());
        app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
        await app.init();
    });

    afterAll(async () => {
        await app?.close();
        for (const [k, v] of Object.entries(savedEnv)) {
            if (v === undefined) delete process.env[k];
            else process.env[k] = v;
        }
        jest.restoreAllMocks();
    });

    beforeEach(() => {
        jest.clearAllMocks();
        redisValues.clear();
        chunkArrays.clear();
        work = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-case-access-'));
        process.chdir(work);
    });

    afterEach(() => {
        process.chdir(home);
        fs.rmSync(work, { recursive: true, force: true });
    });

    describe('1. status: only a global admin or an active member of the case opens an upload', () => {
        it.each(ROUTES)('/%s/status: a user from another case is refused, and nothing is recorded or made', async (route) => {
            const res = await status(route, OUTSIDER, statusQuery(ID));
            expect(res.status).toBe(403);
            expect(redisValues.size).toBe(0);
            expect(tree(work)).toEqual([]);
        });

        it.each(ROUTES)('/%s/status: a member and a global admin are still answered', async (route) => {
            expect((await status(route, MEMBER, statusQuery(ID))).body).toEqual({ max: 0, msg: 1, parts: [] });
            expect((await status(route, ADMIN, statusQuery(`${ID}-admin`))).body).toEqual({ max: 0, msg: 1, parts: [] });
            expect(tree(work)).toEqual(['assets', 'assets/doc', `assets/doc/case${CASE}`]);
        });

        it('refuses an upload job (nUPid) of another case', async () => {
            const res = await status('upload', MEMBER, statusQuery(ID, { nUPid: O_UPID }));
            expect(res.status).toBe(403);
            expect([...redisValues.keys()].filter((k) => k.startsWith('upload-owner/'))).toEqual([]);
            expect(tree(work)).toEqual([]);
        });

        it('refuses a case id that is not a cloud case uuid (the venue sends CaseMaster uuids)', async () => {
            const res = await status('realtime-upload', MEMBER, statusQuery(ID, { nCaseid: '1091', cPath: 'doc/case1091/s_1.PDF' }));
            expect(res.status).toBe(403);
            expect(tree(work)).toEqual([]);
        });

        it('refuses a second user re-opening an identifier someone else opened; the owner may re-open it (resume)', async () => {
            expect((await status('upload', MEMBER, statusQuery(ID))).status).toBe(200);
            const res = await status('upload', MEMBER2, statusQuery(ID, { cPath: `doc/case${CASE}/file_2.PDF` }));
            expect(res.status).toBe(403);
            // the owner record (owner and the path it joins into) is unchanged
            expect(JSON.parse(redisValues.get(`upload-owner/${ID}`)!)).toEqual(expect.objectContaining({ u: MEMBER, p: `doc/case${CASE}/file_1.PDF` }));
            expect((await status('upload', MEMBER, statusQuery(ID))).status).toBe(200);
        });
    });

    describe('1. upload-chunk: only the user who opened the upload adds chunks to it', () => {
        it.each(ROUTES)('/%s/upload-chunk: a chunk for an identifier nobody opened is refused; nothing is written', async (route) => {
            const res = await chunk(route, MEMBER, [['identifier', ID], ['chunkNumber', '0'], ['nUPid', UPID]]);
            expect(res.status).toBe(403);
            expect(rds.pushAndTrimList).not.toHaveBeenCalled();
            expect(tree(work)).toEqual([]);
        });

        it.each(ROUTES)('/%s/upload-chunk: a chunk for another user\'s upload is refused; nothing is written', async (route) => {
            await status(route, MEMBER, statusQuery(ID)).expect(200);
            for (const user of [OUTSIDER, MEMBER2]) {
                const res = await chunk(route, user, [['identifier', ID], ['chunkNumber', '0'], ['nUPid', UPID]]);
                expect(res.status).toBe(403);
            }
            expect(rds.pushAndTrimList).not.toHaveBeenCalled();
            expect(tree(work)).toEqual(['assets', 'assets/doc', `assets/doc/case${CASE}`]);
        });

        it.each(ROUTES)('/%s/upload-chunk: the owner\'s chunks are still written', async (route) => {
            await status(route, MEMBER, statusQuery(ID)).expect(200);
            const res = await chunk(route, MEMBER, [['identifier', ID], ['chunkNumber', '0'], ['nUPid', UPID]]);
            expect(res.status).toBe(201);
            expect(tree(work)).toContain(`assets/upload-chunks/${ID}/0`);
        });
    });

    describe('1. complete-upload: the case, every id in it, and the opened path', () => {
        it.each(ROUTES)('/%s/complete-upload: a user from another case cannot complete into the case', async (route) => {
            await status(route, MEMBER, statusQuery(ID)).expect(200);
            const res = await complete(route, OUTSIDER, completeBody(ID));
            expect(res.status).toBe(403);
            expect(queues['sequence-file-merge'].add).not.toHaveBeenCalled();
            expect(rds.countInc).not.toHaveBeenCalled();
        });

        it.each([
            ['nSectionid', O_SECTION],
            ['nBundleid', O_BUNDLE],
            ['nBundledetailid', O_DOC],   // a replace: et_upload_updatefileinfo rewrites that document's path
            ['nUPid', O_UPID],
            ['nUDid', O_UDID],
        ])('refuses %s of another case (member of the case named)', async (field, value) => {
            await status('upload', MEMBER, statusQuery(ID)).expect(200);
            const res = await complete('upload', MEMBER, completeBody(ID, { [field]: value }));
            expect(res.status).toBe(403);
            expect(queues['sequence-file-merge'].add).not.toHaveBeenCalled();
        });

        it('refuses completing into another name than the one opened (the chunks went to the opened path)', async () => {
            await status('upload', MEMBER, statusQuery(ID)).expect(200);
            const res = await complete('upload', MEMBER, completeBody(ID, { name: 'file_2' }));
            expect(res.status).toBe(403);
            expect(queues['sequence-file-merge'].add).not.toHaveBeenCalled();
        });

        it.each(ROUTES)('/%s/complete-upload: refuses an upload another member opened, and one nobody opened', async (route) => {
            await status(route, MEMBER, statusQuery(ID)).expect(200);
            expect((await complete(route, MEMBER2, completeBody(ID))).status).toBe(403);
            expect((await complete(route, MEMBER, completeBody(`${ID}-never-opened`))).status).toBe(403);
            expect(queues['sequence-file-merge'].add).not.toHaveBeenCalled();
        });

        it('a legit legacy completion (member, the case\'s own section, bundle, document and upload rows) queues the merge as the token user', async () => {
            await status('upload', MEMBER, statusQuery(ID)).expect(200);
            holdAll(ID);
            const res = await complete('upload', MEMBER, completeBody(ID, { nBundledetailid: DOC }));
            expect(res.status).toBe(201);
            expect(res.body).toEqual({ msg: 1, value: 'Merge started...' });
            expect(queues['sequence-file-merge'].add).toHaveBeenCalledWith(
                expect.objectContaining({ fileId: ID, path: `doc/case${CASE}/file_1.PDF`, body: expect.objectContaining({ nMasterid: MEMBER }) }),
                expect.anything(),
            );
        });

        it('a legit venue completion (uuid case, zero ids) and a global admin\'s still queue the merge', async () => {
            const venue = { identifier: '5d0c4b3a-2e1f-4a9b-8c7d-6e5f4a3b2c1d', nUPid: '0', nCaseid: CASE, cPath: `doc/case${CASE}/s_9f8e.txt`, cTotal: '1' };
            await status('realtime-upload', MEMBER, venue).expect(200);
            hold(venue.identifier, 'day 1');
            const res = await complete('realtime-upload', MEMBER, {
                nUDid: 0, nUPid: 0, identifier: venue.identifier, totalChunks: 1, nCaseid: CASE, filetype: 'txt', filesize: 5,
                name: 's_9f8e', nSectionid: SECTION, nBundleid: 0, nBundledetailid: 0, cFilename: 'day1.txt', cPath: venue.cPath,
            });
            expect(res.status).toBe(201);
            await status('upload', ADMIN, statusQuery(`${ID}-admin`)).expect(200);
            holdAll(`${ID}-admin`);
            expect((await complete('upload', ADMIN, completeBody(`${ID}-admin`))).status).toBe(201);
            expect(queues['sequence-file-merge'].add).toHaveBeenCalledTimes(2);
        });

        it.each(ROUTES)('/%s/complete-upload: with a part missing, 409 names it and nothing is queued or counted (item 4)', async (route) => {
            await status(route, MEMBER, statusQuery(ID)).expect(200);
            hold(ID, 'hello ');
            const res = await complete(route, MEMBER, completeBody(ID));
            expect(res.status).toBe(409);
            expect(res.body).toEqual(expect.objectContaining({ missing: [1], message: expect.stringMatching(/missing 1 of 2 parts/) }));
            expect(queues['sequence-file-merge'].add).not.toHaveBeenCalled();
            expect(rds.countInc).not.toHaveBeenCalled();
        });
    });

    describe('1. get-file-url: only doc/case<uuid>/ keys of a case the caller may use', () => {
        const url = (user: string, cPath: string) => http().get('/fileconvert/get-file-url').query({ cPath }).set(token(user));

        it('a user from another case cannot presign the case\'s key', async () => {
            const res = await url(OUTSIDER, `doc/case${CASE}/${DOC}/mail.html`);
            expect(res.status).toBe(403);
            expect(emailService.getSignedUrl).not.toHaveBeenCalled();
        });

        it.each([
            'profile/users/user1.webp',
            '.env',
            `doc/case${CASE}/../case${OTHER_CASE}/x.pdf`,
            `doc/case${CASE}/./x.pdf`,
            `doc/case${CASE}//x.pdf`,
            `doc/case${CASE}/a\\b.pdf`,
            `doc/case${CASE}`,
            `doc/case${CASE}/`,
            'doc/case1091/file_1.PDF',
            `doc/case${OTHER_CASE}/file_1.PDF`,
        ])('refuses key %j even for a member of CASE', async (key) => {
            const res = await url(MEMBER, key);
            expect(res.status).toBe(403);
            expect(emailService.getSignedUrl).not.toHaveBeenCalled();
        });

        it('a member still gets the doc-viewer\'s e-mail key and a document key of its case', async () => {
            for (const key of [`doc/case${CASE}/${DOC}/mail.html`, `doc/case${CASE}/file_1.PDF`]) {
                const res = await url(MEMBER, key);
                expect({ status: res.status, body: res.body }).toEqual({ status: 200, body: { url: 'signed' } });
            }
        });
    });

    describe('1. the other routes that name a case, a section, a document or upload rows', () => {
        const cases: Array<[string, string, string, Record<string, unknown>, jest.Mock]> = [
            ['POST', '/fileconvert/convertfile', OUTSIDER, { nCaseid: CASE, nBundledetailid: DOC }, convertService.fileConvert],
            ['POST', '/fileconvert/convertfile', MEMBER, { nCaseid: CASE, nBundledetailid: O_DOC }, convertService.fileConvert],
            ['POST', '/fileconvert/email_parse', OUTSIDER, { nCaseid: CASE, nBundledetailid: DOC }, emailService.emailParse],
            ['POST', '/fileconvert/email_parse', MEMBER, { nCaseid: CASE, nBundledetailid: O_DOC }, emailService.emailParse],
            ['POST', '/fileconvert/convertfile_multi', OUTSIDER, { nCaseid: CASE, nSectionid: SECTION, jBids: '{}' }, convertService.convertfile_multi],
            ['POST', '/fileconvert/convertfile_multi', MEMBER, { nCaseid: CASE, nSectionid: O_SECTION, jBids: '{}' }, convertService.convertfile_multi],
            ['GET', '/fileconvert/convertlength', OUTSIDER, { nCaseid: CASE }, convertService.getQueueLength],
            ['POST', '/ocr/ocrfile', MEMBER, { nBundledetailid: O_DOC, nOcrtype: 1 }, ocrService.fileOcr],
            ['POST', '/ocr/ocrfile', OUTSIDER, { nBundledetailid: DOC, nOcrtype: 1 }, ocrService.fileOcr],
            ['POST', '/ocr/ocrfile_multi', OUTSIDER, { nCaseid: CASE, nSectionid: SECTION, jBids: '{}', nOcrtype: 1 }, ocrService.folderOcr],
            ['POST', '/ocr/ocrfile_multi', MEMBER, { nCaseid: CASE, nSectionid: O_SECTION, jBids: '{}', nOcrtype: 1 }, ocrService.folderOcr],
            ['POST', '/exports/upload-report', OUTSIDER, { nCaseid: CASE, nUPid: UPID }, exportsService.generateExport],
            ['POST', '/exports/upload-report', MEMBER, { nCaseid: CASE, nUPid: O_UPID }, exportsService.generateExport],
            ['DELETE', '/exports/delete-files', OUTSIDER, { nCaseid: CASE, jFiles: JSON.stringify([UDID]) }, exportsService.deleteFiles],
            ['DELETE', '/exports/delete-files', MEMBER, { nCaseid: CASE, jFiles: JSON.stringify([UDID, O_UDID]) }, exportsService.deleteFiles],
            ['DELETE', '/exports/delete-files', MEMBER, { nCaseid: CASE, jFiles: JSON.stringify({ x: O_UDID }) }, exportsService.deleteFiles],
        ];
        const send = (method: string, url: string, user: string, payload: Record<string, unknown>) =>
            method === 'GET'
                ? http().get(url).query(payload as any).set(token(user))
                : (http() as any)[method.toLowerCase()](url).set(token(user)).send(payload);

        it.each(cases)('%s %s as %s with %j is refused before the service runs', async (method, url, user, payload, service) => {
            const res = await send(method, url, user, payload);
            expect(res.status).toBe(403);
            expect(service).not.toHaveBeenCalled();
        });

        it.each([
            ['POST', '/fileconvert/convertfile', { nCaseid: CASE, nBundledetailid: DOC }, convertService.fileConvert],
            ['POST', '/fileconvert/email_parse', { nCaseid: CASE, nBundledetailid: DOC }, emailService.emailParse],
            ['POST', '/fileconvert/convertfile_multi', { nCaseid: CASE, nSectionid: SECTION, jBids: '{}' }, convertService.convertfile_multi],
            ['GET', '/fileconvert/convertlength', { nCaseid: CASE }, convertService.getQueueLength],
            ['POST', '/ocr/ocrfile', { nBundledetailid: DOC, nOcrtype: 1 }, ocrService.fileOcr],
            ['POST', '/ocr/ocrfile_multi', { nCaseid: CASE, nSectionid: SECTION, jBids: '{}', nOcrtype: 1 }, ocrService.folderOcr],
            ['POST', '/exports/upload-report', { nCaseid: CASE, nUPid: UPID }, exportsService.generateExport],
            ['DELETE', '/exports/delete-files', { nCaseid: CASE, jFiles: JSON.stringify([UDID]) }, exportsService.deleteFiles],
        ] as Array<[string, string, Record<string, unknown>, jest.Mock]>)('%s %s still serves a member of the case', async (method, url, payload, service) => {
            const res = await send(method, url, MEMBER, payload);
            expect(res.status).toBeLessThan(300);
            expect(service).toHaveBeenCalledTimes(1);
        });

        it('a failed access lookup answers 500 and runs nothing', async () => {
            rowQuery.mockResolvedValueOnce({ success: false, error: 'db down' } as any);
            const res = await send('POST', '/fileconvert/convertfile', MEMBER, { nCaseid: CASE, nBundledetailid: DOC });
            expect(res.status).toBe(500);
            expect(convertService.fileConvert).not.toHaveBeenCalled();
        });
    });

    describe('2. image routes keep image types only (the stored file is served from the site)', () => {
        const image = (url: string, fields: Array<[string, string]>, filename: string) => {
            const req = http().post(url).set(token(MEMBER));
            for (const [k, v] of fields) req.field(k, v);
            return req.attach('file', Buffer.from('<svg onload=alert(1)>'), filename);
        };
        const users: Array<[string, string]> = [['rootPath', 'users']];
        const help: Array<[string, string]> = [['rootPath', 'help']];

        it.each([
            ['/profile/upload-image', 'page.html', users],
            ['/profile/upload-image', 'icon.svg', users],
            ['/profile/upload-image', 'x.js', users],
            ['/profile/upload-image', 'anim.gif', users],     // never reached S3: no webp is made for it
            ['/profile/upload-image', 'blob', users],
            ['/helpcenter/upload-image', 'x.svg', help],
            ['/helpcenter/upload-image', 'x.html', help],
            ['/helpcenter/upload-image', 'x.xhtml', help],
            ['/helpcenter/upload-image-ticket', 'x.SVG', []],
            ['/helpcenter/upload-image-ticket', 'x.htm', []],
            ['/helpcenter/upload-image-ticket', 'noext', []],
        ] as Array<[string, string, Array<[string, string]>]>)('%s refuses %j with 400 before anything is written', async (url, filename, fields) => {
            const res = await image(url, fields, filename);
            expect(res.status).toBe(400);
            expect(s3.copyFile).not.toHaveBeenCalled();
            expect(tree(work)).toEqual([]);
        });

        it.each([
            ['/profile/upload-image', 'avatar.webp', users],
            ['/profile/upload-image', 'Photo.JPG', users],
            ['/profile/upload-image', 'scan.jpeg', users],
            ['/helpcenter/upload-image', 'diagram.PNG', help],
            ['/helpcenter/upload-image', 'loop.gif', help],
            ['/helpcenter/upload-image-ticket', 'Screen Shot 2026-09-23.png', []],
        ] as Array<[string, string, Array<[string, string]>]>)('%s still takes %j', async (url, filename, fields) => {
            const res = await image(url, fields, filename);
            expect(res.status).toBe(201);
        });
    });

    describe('3. nMasterid on the multipart chunk routes is the token user', () => {
        // Since item 4 a part queues nothing; the join is queued at complete-upload, for the token user only.
        it.each(ROUTES)('/%s/upload-chunk: a form field nMasterid cannot name the merge-job user', async (route) => {
            const identifier = `${ID}-${route}`;
            await status(route, MEMBER, statusQuery(identifier)).expect(200);
            for (const n of ['0', '1']) {
                const res = await chunk(route, MEMBER, [['identifier', identifier], ['chunkNumber', n], ['nUPid', UPID], ['nMasterid', VICTIM]]);
                expect(res.status).toBe(201);
            }
            const add = queues['sequence-file-merge'].add;
            expect(add).not.toHaveBeenCalled();
            expect((await complete(route, MEMBER, completeBody(identifier, { filesize: 22 }))).status).toBe(201);
            expect(add).toHaveBeenCalledWith(expect.objectContaining({ fileId: identifier, nMasterid: MEMBER }), expect.anything());
            expect(JSON.stringify(add.mock.calls)).not.toContain(VICTIM);
        });
    });

    describe('4. identifiers named like Object members are plain uploads', () => {
        it('"__proto__" does not replace the chunk map\'s prototype; its part is kept like any other', async () => {
            await status('upload', MEMBER, statusQuery('__proto__')).expect(200);
            expect((await chunk('upload', MEMBER, [['identifier', '__proto__'], ['chunkNumber', '0'], ['nUPid', UPID]])).status).toBe(201);
            const map = (app.get(ChunksUploadService) as any).chunkSet;
            expect(Object.getPrototypeOf(map)).toBeNull();
            expect(fs.readFileSync(path.join(work, 'assets', 'upload-chunks', '__proto__', '0'), 'utf8')).toBe('chunk-bytes');
        });

        it('"constructor": a chunk retried after its upload completed is still taken (it was a 500)', async () => {
            await status('upload', MEMBER, statusQuery('constructor')).expect(200);
            holdAll('constructor');
            expect((await complete('upload', MEMBER, completeBody('constructor'))).status).toBe(201);
            const res = await chunk('upload', MEMBER, [['identifier', 'constructor'], ['chunkNumber', '1'], ['nUPid', UPID]]);
            expect(res.status).toBe(201);
            expect(res.body).toEqual({ m: 1, i: '1' });
        });

        it('identifiers "records:obj_<id>" + "obj_<id>" cannot swap another upload\'s merge path (it is joined into its own case file)', async () => {
            // Since item 4 the join path is the one the completed identifier was opened for (its owner record), read at
            // complete-upload; uploads another user opens under names built from it cannot change it.
            const victim = `${ID}-victim`;
            await status('upload', MEMBER, statusQuery(victim)).expect(200);
            const theirs = { nUPid: O_UPID, nCaseid: OTHER_CASE, cPath: `doc/case${OTHER_CASE}/file_9.PDF` };
            await status('upload', OUTSIDER, statusQuery(`records:obj_${victim}`, theirs)).expect(200);
            await status('upload', OUTSIDER, statusQuery(`obj_${victim}`, theirs)).expect(200);
            holdAll(victim);
            expect((await complete('upload', MEMBER, completeBody(victim))).status).toBe(201);
            const add = queues['sequence-file-merge'].add;
            expect(add).toHaveBeenCalledTimes(1);
            expect(add).toHaveBeenCalledWith(expect.objectContaining({ fileId: victim, path: `doc/case${CASE}/file_1.PDF` }), expect.anything());
            expect(JSON.stringify(add.mock.calls)).not.toContain(`case${OTHER_CASE}`);
        });
    });
    describe('1. set-upload-status and upload-job: only upload jobs of a case the caller may use (SEC-U1)', () => {
        const setStatus = (user: string, body: Record<string, unknown>) =>
            http().post('/upload/set-upload-status').set(token(user)).send(body);
        const job = (user: string, jUPids: Array<Record<string, unknown>>, extra: Record<string, unknown> = {}) =>
            http().post('/upload/upload-job').set(token(user)).send({ jUPids, ...extra });
        const item = (nUPid: unknown) => ({ nUPid, nTotal: 2, nComplete: 2, nFailed: 0 });
        const statusWrites = () => rds.setValue.mock.calls.filter(([key]) => String(key).startsWith('file:status:'));
        const nothingTouched = () => {
            expect(statusWrites()).toEqual([]);
            expect(rds.deleteValue).not.toHaveBeenCalled();
            expect(rds.count).not.toHaveBeenCalled();
        };
        afterEach(() => { jobsLookup.fail = false; });

        it("set-upload-status: a member records the status of their case's upload job; a global admin too", async () => {
            expect((await setStatus(MEMBER, { nUPid: UPID, nTotal: 2 })).status).toBe(201);
            expect(statusWrites().map(([key]) => key)).toEqual([`file:status:${UPID}`]);
            expect((await setStatus(ADMIN, { nUPid: UPID, nTotal: 2 })).status).toBe(201);
        });

        it.each([
            ['a user of another case', OUTSIDER, UPID],
            ["a member naming another case's job", MEMBER, O_UPID],
            ['a member naming an upload job that does not exist', MEMBER, '9f9f9f9f-9f9f-4f9f-8f9f-9f9f9f9f9f9f'],
            ['an admin whose account is inactive', OFF_ADMIN, UPID],
        ])('set-upload-status: %s is refused (403) and Redis is not touched', async (_label, user, nUPid) => {
            const res = await setStatus(user, { nUPid, nTotal: 2 });
            expect(res.status).toBe(403);
            nothingTouched();
        });

        it('set-upload-status: the body nMasterid cannot name another user (the check is on the token user)', async () => {
            const res = await setStatus(OUTSIDER, { nUPid: UPID, nTotal: 2, nMasterid: MEMBER });
            expect(res.status).toBe(403);
            // The access-limit release's rule answers first (its case look-up names jobs only, then the 7-param case rule).
            const asUser = rowQuery.mock.calls.filter(([sql, p]) => sql === UPLOAD_JOBS_ACCESS_SQL || p.length === 7);
            expect(asUser.length).toBeGreaterThan(0);
            expect(asUser.every(([, p]) => p[0] === OUTSIDER)).toBe(true);
            nothingTouched();
        });

        it("upload-job: a member's own case jobs are closed as before; a global admin too", async () => {
            expect((await job(MEMBER, [item(UPID)])).status).toBe(201);
            await settle(() => rds.count.mock.calls.length > 0);
            expect(rds.deleteValue).toHaveBeenCalledWith(`file:status:${UPID}`);
            expect((await job(ADMIN, [item(UPID)])).status).toBe(201);
        });

        it.each([
            ['a user of another case', OUTSIDER, [UPID]],
            ['a member naming a job of another case among their own', MEMBER, [UPID, O_UPID]],
            ['a member naming a job that does not exist', MEMBER, ['9f9f9f9f-9f9f-4f9f-8f9f-9f9f9f9f9f9f']],
            ['an admin whose account is inactive', OFF_ADMIN, [UPID]],
        ] as Array<[string, string, string[]]>)('upload-job: %s is refused (403) and Redis is not touched', async (_label, user, ids) => {
            const res = await job(user, ids.map(item));
            expect(res.status).toBe(403);
            await new Promise((r) => setTimeout(r, 20));
            nothingTouched();
        });

        it('upload-job: a job id that is not a uuid is a malformed request (400, the access-limit release rule) and Redis is not touched', async () => {
            const res = await job(MEMBER, [item('not-a-uuid')]);
            expect(res.status).toBe(400);
            await new Promise((r) => setTimeout(r, 20));
            nothingTouched();
        });

        it('a failed look-up answers 500 and touches nothing (fail closed)', async () => {
            jobsLookup.fail = true;
            expect((await setStatus(MEMBER, { nUPid: UPID, nTotal: 2 })).status).toBe(500);
            expect((await job(MEMBER, [item(UPID)])).status).toBe(500);
            nothingTouched();
        });

        it('with the access limit on, an ended member is refused on both routes', async () => {
            const saved = process.env.CASE_ACCESS_ENFORCE;
            process.env.CASE_ACCESS_ENFORCE = 'true';
            gate.check.mockImplementation(async () => ({ kind: 'ended', nCaseid: CASE }));
            try {
                const res = await setStatus(MEMBER, { nUPid: UPID, nTotal: 2 });
                expect(res.status).toBe(403);
                expect(res.body).toEqual({ message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: CASE });
                expect((await job(MEMBER, [item(UPID)])).status).toBe(403);
                nothingTouched();
            } finally {
                gate.check.mockImplementation(async () => ({ kind: 'pass' }));
                if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
            }
        });
    });

    describe('Documents card S2: a replace (complete-upload naming a document) needs View case and Replace duplicate documents', () => {
        const keyReads = () => rowQuery.mock.calls.filter(([sql]) => sql === CASE_KEY_SQL);
        afterEach(() => { keys.off.clear(); keys.fail = false; });

        it.each(ROUTES)('/%s/complete-upload: a replace without the key is 403 with the sentence and the key; no merge, no count', async (route) => {
            await status(route, MEMBER, statusQuery(ID)).expect(200);
            keys.off.add(`${MEMBER}|${DOCS_SERVICE_KEYS.REPLACE_DUPLICATES}`);
            const res = await complete(route, MEMBER, completeBody(ID, { nBundledetailid: DOC }));
            expect(res.status).toBe(403);
            const s = CASE_KEY_DENIED[DOCS_SERVICE_KEYS.REPLACE_DUPLICATES];
            expect(res.body).toEqual({ msg: -1, value: s, message: s, cCode: 'permission_denied', cKey: DOCS_SERVICE_KEYS.REPLACE_DUPLICATES });
            expect(keyReads().map(([, p]) => p)).toEqual([[CASE, MEMBER, VIEW_CASE_KEY], [CASE, MEMBER, DOCS_SERVICE_KEYS.REPLACE_DUPLICATES]]);
            expect(queues['sequence-file-merge'].add).not.toHaveBeenCalled();
            expect(rds.countInc).not.toHaveBeenCalled();
            expect(rds.deleteChunks).not.toHaveBeenCalled();
        });

        it('a replace without View case is refused for View case', async () => {
            await status('upload', MEMBER, statusQuery(ID)).expect(200);
            keys.off.add(`${MEMBER}|${VIEW_CASE_KEY}`);
            const res = await complete('upload', MEMBER, completeBody(ID, { nBundledetailid: DOC }));
            expect(res.status).toBe(403);
            expect(res.body).toEqual(expect.objectContaining({ cKey: VIEW_CASE_KEY }));
            expect(queues['sequence-file-merge'].add).not.toHaveBeenCalled();
        });

        it.each([undefined, null, '0', 0])('a new upload (nBundledetailid %p) is not asked for the key', async (nBundledetailid) => {
            await status('upload', MEMBER, statusQuery(ID)).expect(200);
            keys.off.add(`${MEMBER}|${DOCS_SERVICE_KEYS.REPLACE_DUPLICATES}`);
            const body = completeBody(ID, nBundledetailid === undefined ? {} : { nBundledetailid });
            holdAll(ID);
            expect((await complete('upload', MEMBER, body)).status).toBe(201);
            expect(keyReads()).toEqual([]);
        });

        it('a replace with the key queues the merge; a global admin\'s replace too', async () => {
            await status('upload', MEMBER, statusQuery(ID)).expect(200);
            holdAll(ID);
            expect((await complete('upload', MEMBER, completeBody(ID, { nBundledetailid: DOC }))).status).toBe(201);
            await status('upload', ADMIN, statusQuery(`${ID}-admin`)).expect(200);
            holdAll(`${ID}-admin`);
            expect((await complete('upload', ADMIN, completeBody(`${ID}-admin`, { nBundledetailid: DOC }))).status).toBe(201);
            expect(queues['sequence-file-merge'].add).toHaveBeenCalledTimes(2);
        });

        it('a failed key read is 503 "Try again" and no merge is queued', async () => {
            await status('upload', MEMBER, statusQuery(ID)).expect(200);
            keys.fail = true;
            const res = await complete('upload', MEMBER, completeBody(ID, { nBundledetailid: DOC }));
            expect(res.status).toBe(503);
            expect(res.body).toEqual({ msg: -1, value: 'Try again' });
            expect(queues['sequence-file-merge'].add).not.toHaveBeenCalled();
        });
    });

    describe('UL + UM: /status and /complete-upload refuse upload when UL or UM is denied and switched on', () => {
        const UPLOAD_REFUSED = 'You do not have permission to upload to this case.';
        const permReads = () => db.executeRef.mock.calls.filter(([fn]) => fn === 'pm_get_user_permission');
        afterEach(() => { perm.denied.clear(); perm.on = []; perm.fail = false; });

        it.each([['upload', 'UL'], ['upload', 'UM'], ['realtime-upload', 'UL'], ['realtime-upload', 'UM']])(
            '/%s/status, %s denied and switched on: 403, no owner claim, no folder, no chunk state', async (route, code) => {
                perm.denied.set(`${MEMBER}|${CASE}`, [code]);
                perm.on = ['UL', 'UM'];
                const res = await status(route, MEMBER, statusQuery(ID));
                expect(res.status).toBe(403);
                expect(res.body).toEqual({ msg: -1, value: UPLOAD_REFUSED });
                expect(redisValues.size).toBe(0);
                expect(tree(work)).toEqual([]);
            });

        it.each(ROUTES)('/%s/upload-chunk: a chunk after a refused /status is refused (the owner check covers it)', async (route) => {
            perm.denied.set(`${MEMBER}|${CASE}`, ['UL']);
            perm.on = ['UL'];
            expect((await status(route, MEMBER, statusQuery(ID))).status).toBe(403);
            const res = await chunk(route, MEMBER, [['identifier', ID], ['chunkNumber', '0'], ['nUPid', UPID]]);
            expect(res.status).toBe(403);
            expect(rds.pushAndTrimList).not.toHaveBeenCalled();
            expect(tree(work)).toEqual([]);
        });

        it.each([['upload', 'UL'], ['upload', 'UM'], ['realtime-upload', 'UL'], ['realtime-upload', 'UM']])(
            '/%s/complete-upload, %s denied and switched on after /status: 403, no merge queued, no count', async (route, code) => {
                await status(route, MEMBER, statusQuery(ID)).expect(200);
                perm.denied.set(`${MEMBER}|${CASE}`, [code]);
                perm.on = ['UL', 'UM'];
                rds.getValue.mockClear();
                const res = await complete(route, MEMBER, completeBody(ID));
                expect(res.status).toBe(403);
                expect(res.body).toEqual({ msg: -1, value: UPLOAD_REFUSED });
                expect(queues['sequence-file-merge'].add).not.toHaveBeenCalled();
                expect(rds.countInc).not.toHaveBeenCalled();
                expect(rds.deleteChunks).not.toHaveBeenCalled();
                expect(rds.getValue.mock.calls.filter(([k]) => String(k).startsWith('upload-owner/'))).toEqual([]);
            });

        it('denied but switched off: /status and /complete-upload are answered as before', async () => {
            perm.denied.set(`${MEMBER}|${CASE}`, ['UL', 'UM']);
            perm.on = ['ED'];
            await status('upload', MEMBER, statusQuery(ID)).expect(200);
            holdAll(ID);
            expect((await complete('upload', MEMBER, completeBody(ID))).status).toBe(201);
            expect(permReads().map(([, p]) => p)).toEqual([{ nCaseid: CASE, nMasterid: MEMBER }, { nCaseid: CASE, nMasterid: MEMBER }]);
        });

        it('a user of another case is refused by membership before any permission read', async () => {
            perm.on = ['UL', 'UM'];
            expect((await status('upload', OUTSIDER, statusQuery(ID))).status).toBe(403);
            expect(permReads()).toEqual([]);
        });

        it('a failed permission read is a 503 "Try again" and nothing is claimed or made', async () => {
            perm.fail = true;
            const res = await status('upload', MEMBER, statusQuery(ID));
            expect(res.status).toBe(503);
            expect(res.body).toEqual({ msg: -1, value: 'Try again' });
            expect(redisValues.size).toBe(0);
            expect(tree(work)).toEqual([]);
        });

        it('set-upload-status and upload-job (notices) do not read UL / UM', async () => {
            perm.denied.set(`${MEMBER}|${CASE}`, ['UL', 'UM']);
            perm.on = ['UL', 'UM'];
            expect((await http().post('/upload/set-upload-status').set(token(MEMBER)).send({ nUPid: UPID, nTotal: 2 })).status).toBe(201);
            expect(permReads()).toEqual([]);
        });
    });

    describe('per-case access limit (switch on, the gate says the caller access has ended)', () => {
        const saved = process.env.CASE_ACCESS_ENFORCE;
        beforeEach(() => { process.env.CASE_ACCESS_ENFORCE = 'true'; gate.check.mockImplementation(async () => ({ kind: 'ended', nCaseid: CASE })); });
        afterEach(() => {
            gate.check.mockImplementation(async () => ({ kind: 'pass' }));
            if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
        });

        it.each(ROUTES)('/%s/status: an ended member gets the 403 body and nothing is recorded or made', async (route) => {
            const res = await status(route, MEMBER, statusQuery(ID));
            expect(res.status).toBe(403);
            expect(res.body).toEqual({ message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: CASE });
            expect(redisValues.size).toBe(0);
            expect(tree(work)).toEqual([]);
        });

        it('a non-ended member is answered with the switch on, and the gate was asked', async () => {
            gate.check.mockImplementation(async () => ({ kind: 'pass' }));
            const res = await status('upload', MEMBER, statusQuery(ID));
            expect(res.status).toBe(200);
            expect(res.body).toEqual({ max: 0, msg: 1, parts: [] });
            expect(gate.check).toHaveBeenCalled();
        });

        it('a global admin is not asked and is still answered', async () => {
            const res = await status('upload', ADMIN, statusQuery(`${ID}-admin`));
            expect(res.status).toBe(200);
            expect(gate.check).not.toHaveBeenCalled();
        });

        it('with the switch off the same ended member is answered', async () => {
            delete process.env.CASE_ACCESS_ENFORCE;
            expect((await status('upload', MEMBER, statusQuery(ID))).status).toBe(200);
            expect(gate.check).not.toHaveBeenCalled();
        });
    });
});
