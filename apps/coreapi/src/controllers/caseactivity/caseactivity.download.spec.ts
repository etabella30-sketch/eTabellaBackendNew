import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as fs from 'fs';
import * as jwt from 'jsonwebtoken';
import * as os from 'os';
import * as path from 'path';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { CaseAccessGateService } from '@app/global/case-access';
import { ACTIVE_CASE_MEMBER_SQL } from '@app/permissions';
import { CaseactivityController } from './caseactivity.controller';
import { CaseactivityService } from '../../services/caseactivity/caseactivity.service';
import { DownloadexcelService } from '../../services/caseactivity/downloadexcel/downloadexcel.service';
import { withActiveAccountCache } from '@app/global/middleware/account-status.testing';

// GET caseactivity/download through a real Nest HTTP app wired like CaseactivityModule: the real controller and
// service behind JwtMiddleware (forRoutes(Controller)) and main.ts's global ValidationPipe. Only the database, Redis,
// config and the access-limit gate are fakes. ASSETS is a temp folder; a secret file sits next to it, outside it.

const express = require('express');

const SECRET = 'caseactivity-download-secret';
const MEMBER = '11111111-1111-4111-8111-111111111111';
const OUTSIDER = '22222222-2222-4222-8222-222222222222';
const ADMIN = '33333333-3333-4333-8333-333333333333';
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const OTHER_CASE = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const FILE = 'Pagination_1733300000000.xlsx';
const REL = `doc/case${CASE}/${FILE}`;
const EXPORT_BYTES = 'case-export-bytes';
const OUTSIDE_BYTES = 'OUTSIDE-ASSETS-SECRET';

const INVALID = { msg: -1, value: 'Invalid file.' };
const REFUSED = { msg: -1, value: 'Case access required' };
const NOT_FOUND = { msg: -1, value: 'File not found.' };
const FAILED = { msg: -1, value: 'Could not download the file.' };

let tmpRoot = '';
let assets = '';

const members = new Set([`${CASE}|${MEMBER}`, `${OTHER_CASE}|${MEMBER}`]);
const memberRows = async (sql: string, params: any[]) => {
    if (sql === ACTIVE_CASE_MEMBER_SQL) return { success: true, data: members.has(`${params[0]}|${params[1]}`) ? [{ '?column?': 1 }] : [] };
    return { success: false, error: 'unexpected query' };
};
const db = { rowQuery: jest.fn(memberRows), executeRef: jest.fn(async () => ({ success: true, data: [] })) };
const rds = { getValue: jest.fn(withActiveAccountCache(async (key: string) => JSON.stringify({ id: 'browser-1', a: key === `user/${ADMIN}` }))), deleteValue: jest.fn() };
const gate = { check: jest.fn(async (): Promise<any> => ({ kind: 'pass' })) };

@Module({
    controllers: [CaseactivityController],
    providers: [
        CaseactivityService,
        { provide: DownloadexcelService, useValue: { generateExcel: jest.fn() } },
        { provide: DbService, useValue: db },
        { provide: RedisDbService, useValue: rds },
        { provide: ConfigService, useValue: { get: (k: string) => (k === 'JWT_SECRET' ? SECRET : k === 'ASSETS' ? assets : undefined) } },
        { provide: CaseAccessGateService, useValue: gate },
    ],
})
class ProbeModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        consumer.apply(JwtMiddleware).forRoutes(CaseactivityController);
    }
}

const token = (userId: string) => jwt.sign({ userId, broweserId: 'browser-1' }, SECRET);

/** Reads every reply as text, the downloaded file included. */
const asText = (res: any, cb: (err: Error | null, body: string) => void) => {
    let data = '';
    res.setEncoding('utf8');
    res.on('data', (chunk: string) => { data += chunk; });
    res.on('end', () => cb(null, data));
};

describe('GET caseactivity/download (HTTP)', () => {
    let app: INestApplication;
    let download: jest.SpyInstance;

    const get = (cPath: string, user: string, extra: Record<string, string> = {}) =>
        request(app.getHttpServer()).get('/caseactivity/download').query({ cPath, ...extra })
            .set('Authorization', `Bearer ${token(user)}`).buffer(true).parse(asText);
    const json = (res: any) => JSON.parse(res.body);
    const memberLookups = () => db.rowQuery.mock.calls.filter((c) => c[0] === ACTIVE_CASE_MEMBER_SQL).map((c) => c[1]);

    beforeAll(async () => {
        jest.spyOn(console, 'log').mockImplementation(() => undefined);
        tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'caseactivity-dl-'));
        assets = path.join(tmpRoot, 'assets') + path.sep; // production ASSETS ends with a separator (the producer concatenates)
        fs.mkdirSync(path.join(assets, 'doc', `case${CASE}`), { recursive: true });
        fs.mkdirSync(path.join(assets, 'doc', `case${OTHER_CASE}`), { recursive: true });
        fs.writeFileSync(path.join(assets, REL), EXPORT_BYTES);
        fs.writeFileSync(path.join(assets, 'doc', `case${OTHER_CASE}`, FILE), EXPORT_BYTES);
        fs.writeFileSync(path.join(tmpRoot, 'secret.txt'), OUTSIDE_BYTES);

        const moduleRef = await Test.createTestingModule({ imports: [ProbeModule] }).compile();
        app = moduleRef.createNestApplication({ logger: false });
        app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
        await app.init();
    });
    afterAll(async () => {
        await app?.close();
        jest.restoreAllMocks();
        if (tmpRoot) fs.rmSync(tmpRoot, { recursive: true, force: true });
    });
    beforeEach(() => {
        db.rowQuery.mockReset().mockImplementation(memberRows);
        gate.check.mockReset().mockImplementation(async () => ({ kind: 'pass' }));
        download?.mockRestore();
        download = jest.spyOn(express.response, 'download');
    });

    it('serves the export to a member of its case, from inside ASSETS, under the parsed file name', async () => {
        const res = await get(REL, MEMBER);
        expect(res.status).toBe(200);
        expect(res.body).toBe(EXPORT_BYTES);
        expect(res.headers['content-disposition']).toBe(`attachment; filename="${FILE}"`);
        expect(download).toHaveBeenCalledTimes(1);
        expect(download.mock.calls[0][0]).toBe(path.resolve(assets, REL));
        expect(download.mock.calls[0][1]).toBe(FILE);
        expect(memberLookups()).toEqual([[CASE, MEMBER]]);
    });

    it.each([
        ['a parent of ASSETS', '../secret.txt'],
        ['a climb out of the case folder', `doc/case${CASE}/../../../secret.txt`],
        ['a climb after the file name', `doc/case${CASE}/${FILE}/../../../../secret.txt`],
        ['a backslash climb', '..\\secret.txt'],
        ['another file inside ASSETS', `doc/case${CASE}/notes.txt`],
    ])('refuses %s with 400 before any look-up or file access', async (_label, cPath) => {
        const res = await get(cPath, MEMBER);
        expect({ status: res.status, body: res.body }).toEqual({ status: 400, body: JSON.stringify(INVALID) });
        expect(res.body).not.toContain(OUTSIDE_BYTES);
        expect(download).not.toHaveBeenCalled();
        expect(db.rowQuery).not.toHaveBeenCalled();
        expect(gate.check).not.toHaveBeenCalled();
    });

    it('refuses the export of a case the caller is not a member of (403, nothing served)', async () => {
        const res = await get(`doc/case${OTHER_CASE}/${FILE}`, OUTSIDER);
        expect({ status: res.status, body: json(res) }).toEqual({ status: 403, body: REFUSED });
        expect(download).not.toHaveBeenCalled();
        expect(memberLookups()).toEqual([[OTHER_CASE, OUTSIDER]]);
        expect(gate.check).not.toHaveBeenCalled();
    });

    it('checks the verified caller, not an nMasterid the query names', async () => {
        const res = await get(REL, OUTSIDER, { nMasterid: MEMBER });
        expect({ status: res.status, body: json(res) }).toEqual({ status: 403, body: REFUSED });
        expect(download).not.toHaveBeenCalled();
        expect(memberLookups()).toEqual([[CASE, OUTSIDER]]);
    });

    it('refuses a request with no verified caller even when the query names a member (HEAD skips JwtMiddleware here)', async () => {
        const res = await request(app.getHttpServer()).head('/caseactivity/download').query({ cPath: REL, nMasterid: MEMBER });
        expect(res.status).toBe(403);
        expect(download).not.toHaveBeenCalled();
        expect(db.rowQuery).not.toHaveBeenCalled();
    });

    it('serves a platform admin who is not a member of the case, without a membership look-up', async () => {
        const res = await get(REL, ADMIN);
        expect(res.status).toBe(200);
        expect(res.body).toBe(EXPORT_BYTES);
        expect(memberLookups()).toEqual([]);
    });

    describe('with the access limit switched on', () => {
        const saved = process.env.CASE_ACCESS_ENFORCE;
        beforeEach(() => { process.env.CASE_ACCESS_ENFORCE = 'true'; });
        afterEach(() => { if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved; });

        it('refuses a member whose access to the case has ended with the standard 403, and serves nothing', async () => {
            gate.check.mockImplementation(async () => ({ kind: 'ended', nCaseid: CASE }));
            const res = await get(REL, MEMBER);
            expect(res.status).toBe(403);
            expect(json(res)).toEqual({ message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: CASE });
            expect(download).not.toHaveBeenCalled();
            expect(gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE }]);
        });

        it('answers 503 when the limit cannot be checked, and serves nothing', async () => {
            gate.check.mockImplementation(async () => { throw new Error('db down'); });
            const res = await get(REL, MEMBER);
            expect(res.status).toBe(503);
            expect(json(res).cCode).toBe('check_unavailable');
            expect(download).not.toHaveBeenCalled();
        });

        it('serves a member whose access has not ended', async () => {
            const res = await get(REL, MEMBER);
            expect(res.status).toBe(200);
            expect(res.body).toBe(EXPORT_BYTES);
            expect(gate.check).toHaveBeenCalledTimes(1);
        });
    });

    it('answers 404 without a path when the export is not there', async () => {
        const res = await get(`doc/case${CASE}/Pagination_999.xlsx`, MEMBER);
        expect({ status: res.status, body: json(res) }).toEqual({ status: 404, body: NOT_FOUND });
        expect(res.body).not.toContain(tmpRoot);
        expect(res.body).not.toContain('ENOENT');
    });

    it('answers exactly the generic 500 body for any other error, with no path or error text', async () => {
        const full = path.resolve(assets, REL);
        download.mockImplementationOnce(function (_p: string, _n: string, cb: (err: Error) => void) {
            cb(Object.assign(new Error(`EACCES: permission denied, open '${full}'`), { code: 'EACCES' }));
        });
        const res = await get(REL, MEMBER);
        expect({ status: res.status, body: json(res) }).toEqual({ status: 500, body: FAILED });
        expect(res.body).not.toContain(tmpRoot);
        expect(res.body).not.toContain('EACCES');
        expect(res.body).not.toContain('permission denied');
    });
});
