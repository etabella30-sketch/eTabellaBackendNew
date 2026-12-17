import 'reflect-metadata';
import { INestApplication, MiddlewareConsumer, Module, NestModule, RequestMethod, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { EventLogService } from '@app/global/utility/event-log/event-log.service';
import { PasswordHashService } from '@app/global/utility/cryptography/password-hash.service';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { CaseAdminMiddleware } from '@app/global/middleware/case.admin.middleware';
import { ADMIN, bearer, CASE_ADMIN, MEMBER, STRANGER, jwtConfig, caseObjectWorld } from '@app/global/testing/case-object-world';
import { TeamSetupController } from './team-setup.controller';
import { TeamSetupService } from '../../services/team/team-setup/team-setup.service';
import { TeamSetupModule } from '../../modules/team/team-setup.module';
import {
  ACCESS_LIMIT_AUDITED, ACCESS_LIMIT_LOG_CATEGORY, ACCESS_LIMIT_OLD_SQL, ACCESS_LIMIT_REFUSAL_CODES, AccessLimitAuditMiddleware,
  accessLimitLogData, refusalCode,
} from '../../services/team/team-setup/access-limit-audit';

/*
 * Task 27 R3: every set, clear and refusal of POST team-setup/accesslimit writes ONE audit entry (who, when, target,
 * case, old value, new value, result and reason code) through EventLogService.insertLog (category 22, et_log_user ->
 * UserLog). A failed audit write never blocks or changes the limit write.
 */

const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const USER = '11111111-1111-4111-8111-111111111111';
const ME = '66666666-6666-4666-8666-666666666666';
const OLD = new Date('2027-01-01T00:00:00.000Z');

describe('access limit audit (Task 27 R3)', () => {
  const quiet = { error: jest.fn(), warn: jest.fn(), log: jest.fn() };

  function make(opts: { sp?: any; old?: any; insertLog?: jest.Mock } = {}) {
    const executeRef = jest.fn(async () => opts.sp ?? { success: true, data: [[{ msg: 1, value: 'Updated', dAccessEnd: new Date('2027-02-01T00:00:00.000Z') }]] });
    const rowQuery = jest.fn(async (sql: string) => {
      if (sql === ACCESS_LIMIT_OLD_SQL) return opts.old ?? { success: true, data: [{ dOld: OLD, nRows: 1 }] };
      return { success: false };
    });
    const gate = { forget: jest.fn() };
    const eventLog = { insertLog: opts.insertLog ?? jest.fn(async () => [[{ nLogid: 'x' }]]) };
    const service = new TeamSetupService({ executeRef, rowQuery } as any, {} as any, {} as any, gate as any, undefined, eventLog as any);
    (service as any).logger = quiet;
    return { service, executeRef, rowQuery, gate, eventLog };
  }
  const entry = (eventLog: { insertLog: jest.Mock }, i = 0) => eventLog.insertLog.mock.calls[i][0];

  beforeEach(() => jest.clearAllMocks());

  describe('service', () => {
    it('a set writes one entry: actor, case, target, old, new, requested, result, code, time', async () => {
      const { service, eventLog, rowQuery, executeRef } = make();
      const before = Date.now();
      const out = await service.setAccessLimit({ nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: '2027-02-01T00:00:00.000Z' } as any);

      expect(out).toMatchObject({ msg: 1, value: 'Updated' });
      expect(rowQuery).toHaveBeenCalledWith(ACCESS_LIMIT_OLD_SQL, [CASE, USER]);
      expect(rowQuery.mock.invocationCallOrder[0]).toBeLessThan(executeRef.mock.invocationCallOrder[0]);
      expect(eventLog.insertLog).toHaveBeenCalledTimes(1);
      const e = entry(eventLog);
      expect(e).toMatchObject({ nLCatid: ACCESS_LIMIT_LOG_CATEGORY, nMasterid: ME, cRemark: 'Case access limit set' });
      expect(e.jData).toMatchObject({
        cKind: 'case_access_limit', nActorid: ME, nCaseid: CASE, nUserid: USER,
        dOld: '2027-01-01T00:00:00.000Z', bOldKnown: true, dNew: '2027-02-01T00:00:00.000Z',
        dRequested: '2027-02-01T00:00:00.000Z', cResult: 'updated', cCode: 'set',
      });
      const at = Date.parse(e.jData.dAt);
      expect(at).toBeGreaterThanOrEqual(before);
      expect(at).toBeLessThanOrEqual(Date.now());
    });

    it('a clear writes one entry with new value null and code cleared', async () => {
      const { service, eventLog } = make({ sp: { success: true, data: [[{ msg: 1, value: 'Updated', dAccessEnd: null }]] } });
      await service.setAccessLimit({ nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: null } as any);

      expect(eventLog.insertLog).toHaveBeenCalledTimes(1);
      expect(entry(eventLog).cRemark).toBe('Case access limit cleared');
      expect(entry(eventLog).jData).toMatchObject({ dOld: '2027-01-01T00:00:00.000Z', dNew: null, dRequested: null, cResult: 'updated', cCode: 'cleared' });
    });

    it.each(Object.entries(ACCESS_LIMIT_REFUSAL_CODES))('a refusal "%s" writes one entry with code %s; the value stays the old one', async (value, code) => {
      const { service, eventLog, gate } = make({ sp: { success: true, data: [[{ msg: -1, value }]] } });
      const out = await service.setAccessLimit({ nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: '2027-02-01T00:00:00Z' } as any);

      expect(out).toEqual({ msg: -1, value });
      expect(gate.forget).not.toHaveBeenCalled();
      expect(eventLog.insertLog).toHaveBeenCalledTimes(1);
      expect(entry(eventLog).cRemark).toBe(`Case access limit refused: ${code}`);
      expect(entry(eventLog).jData).toMatchObject({
        dOld: '2027-01-01T00:00:00.000Z', dNew: '2027-01-01T00:00:00.000Z', dRequested: '2027-02-01T00:00:00Z', cResult: 'refused', cCode: code,
      });
    });

    it('an unknown refusal sentence is logged as refused', async () => {
      const { service, eventLog } = make({ sp: { success: true, data: [[{ msg: -1, value: 'Something new' }]] } });
      await service.setAccessLimit({ nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: null } as any);
      expect(entry(eventLog).jData).toMatchObject({ cResult: 'refused', cCode: 'refused' });
    });

    it('a database failure of the write is logged as failed (db_error), the answer is unchanged', async () => {
      const { service, eventLog } = make({ sp: { success: false, error: 'connect ECONNREFUSED 10.0.0.9:5432' } });
      const out = await service.setAccessLimit({ nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: null } as any);

      expect(out).toEqual({ msg: -1, value: 'Could not save the access limit' });
      expect(entry(eventLog).jData).toMatchObject({ cResult: 'failed', cCode: 'db_error', dNew: '2027-01-01T00:00:00.000Z' });
      expect(JSON.stringify(entry(eventLog))).not.toContain('ECONNREFUSED');
    });

    it('the old value could not be read: the write still happens and the entry says so', async () => {
      const { service, eventLog, executeRef } = make({ old: { success: false, error: 'x' } });
      await service.setAccessLimit({ nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: null } as any);

      expect(executeRef).toHaveBeenCalledTimes(1);
      expect(entry(eventLog).jData).toMatchObject({ dOld: null, bOldKnown: false, cResult: 'updated' });
    });

    it('a member with no row yet (old null) and a person with no limit read as null', async () => {
      const { service, eventLog } = make({ old: { success: true, data: [{ dOld: null, nRows: 1 }] } });
      await service.setAccessLimit({ nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: '2027-02-01T00:00:00Z' } as any);
      expect(entry(eventLog).jData).toMatchObject({ dOld: null, bOldKnown: true });
    });

    it.each([
      ['throws', jest.fn(async () => { throw new Error('log table down'); })],
      ['answers msg -1', jest.fn(async () => ({ msg: -1, value: 'Failed to insert log' }))],
    ])('the audit write %s: the limit answer and the cache drop are unchanged; the failure is logged with ids only', async (_l, insertLog) => {
      const { service, gate } = make({ insertLog });
      const out = await service.setAccessLimit({ nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: '2027-02-01T00:00:00.000Z' } as any);

      expect(out).toMatchObject({ msg: 1, value: 'Updated' });
      expect(gate.forget).toHaveBeenCalledWith(USER, CASE);
      expect(quiet.error).toHaveBeenCalledTimes(1);
      expect(String(quiet.error.mock.calls[0][0])).toContain(CASE);
    });

    it('no token or password ever reaches the entry', async () => {
      const { service, eventLog } = make();
      await service.setAccessLimit({ nCaseid: CASE, nUserid: USER, nMasterid: ME, dAccessEnd: null, cPassword: 'secret', token: 'eyJabc' } as any);
      expect(JSON.stringify(entry(eventLog))).not.toMatch(/secret|eyJ/);
    });
  });

  describe('helpers', () => {
    it('accessLimitLogData: no actor uuid, no entry; garbage values are not copied', () => {
      expect(accessLimitLogData({ actor: 'x', nCaseid: CASE, nUserid: USER, cResult: 'refused', cCode: 'invalid_request' })).toBeNull();
      const d = accessLimitLogData({ actor: ME, nCaseid: '<script>', nUserid: 5, dRequested: 'DROP TABLE x; --', cResult: 'refused', cCode: 'invalid_request' })!;
      expect(d.jData).toMatchObject({ nCaseid: null, nUserid: null, dRequested: '[invalid]' });
    });

    it('refusalCode reads cCode from the body or from the filter\'s detailedError, then the middleware text, then the status', () => {
      expect(refusalCode(403, { cCode: 'case_access_ended' })).toBe('case_access_ended');
      expect(refusalCode(403, { statusCode: 403, message: 'Your access to this case has ended.', detailedError: JSON.stringify({ cCode: 'case_access_ended' }) })).toBe('case_access_ended');
      expect(refusalCode(403, { message: 'Case Admin rights required' })).toBe('not_case_admin');
      expect(refusalCode(400, { message: ['x'] })).toBe('invalid_request');
      expect(refusalCode(503, undefined)).toBe('http_503');
      expect(refusalCode(403, { cCode: 'Robert"); DROP' })).toBe('http_403');
    });
  });

  describe('controller and module', () => {
    it('the controller marks the request as audited after the service answered', async () => {
      const service = { setAccessLimit: jest.fn().mockResolvedValue({ msg: 1 }) };
      const controller = new TeamSetupController(service as any);
      const req: any = {};
      await controller.setAccessLimit({ nCaseid: CASE } as any, req);
      expect(req[ACCESS_LIMIT_AUDITED]).toBe(true);
    });

    it('TeamSetupModule runs the audit middleware on POST accesslimit only, after JwtMiddleware and before CaseAdminMiddleware', () => {
      const chains: any[] = [];
      const consumer: any = { apply: (...middleware: any[]) => ({ forRoutes: (...routes: any[]) => { chains.push({ middleware, routes }); return consumer; } }) };
      new TeamSetupModule().configure(consumer);
      const order = chains.map((c) => c.middleware[0]);
      const audit = order.indexOf(AccessLimitAuditMiddleware);
      expect(audit).toBeGreaterThan(order.indexOf(JwtMiddleware));
      expect(audit).toBeLessThan(order.indexOf(CaseAdminMiddleware));
      expect(chains[audit].routes).toEqual([{ path: 'team-setup/accesslimit', method: RequestMethod.POST }]);
    });
  });

  describe('HTTP: one entry per request, refusals before the service included', () => {
    let app: INestApplication;
    const world = caseObjectWorld({});
    let keysOff: string[] = [];
    const insertLog = jest.fn(async () => [[{ nLogid: 'x' }]]);
    const sp = jest.fn(async () => ({ success: true, data: [[{ msg: 1, value: 'Updated', dAccessEnd: null }]] }));
    const rowQuery = jest.fn(async (sql: string, params: any[]) => {
      if (/"nRoleid" = \$3/.test(sql)) return { success: true, data: params[1] === CASE_ADMIN ? [{ '?column?': 1 }] : [] };
      // People card (2026-12-11): the Case Admin has View case and Set access end date on unless a test turns them off.
      if (/et_my_case_allows/.test(sql)) return { success: true, data: [{ ok: !keysOff.includes(String(params[2])) }] };
      if (sql === ACCESS_LIMIT_OLD_SQL) return { success: true, data: [{ dOld: null, nRows: 1 }] };
      return { success: false };
    });

    @Module({
      controllers: [TeamSetupController],
      providers: [
        TeamSetupService, PasswordHashService,
        { provide: DbService, useValue: { rowQuery, executeRef: sp } },
        { provide: CaseAccessGateService, useValue: { forget: jest.fn() } },
        { provide: RedisDbService, useValue: world.rds },
        { provide: ConfigService, useValue: jwtConfig },
        { provide: EventLogService, useValue: { insertLog } },
      ],
    })
    class HarnessModule implements NestModule {
      configure(consumer: MiddlewareConsumer) {
        (TeamSetupModule.prototype as any).configure.call(this, consumer);
      }
    }

    const post = (user: string, body: object) => request(app.getHttpServer()).post('/team-setup/accesslimit').set(bearer(user)).send(body);
    const flush = () => new Promise((r) => setTimeout(r, 20));

    beforeAll(async () => {
      jest.spyOn(console, 'log').mockImplementation(() => undefined);
      const moduleRef = await Test.createTestingModule({ imports: [HarnessModule] }).compile();
      app = moduleRef.createNestApplication({ logger: false });
      app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
      app.useGlobalFilters(new HttpErrorFilter());
      await app.init();
    });
    afterAll(async () => { await app?.close(); jest.restoreAllMocks(); });
    beforeEach(() => { insertLog.mockClear(); sp.mockClear(); keysOff = []; });

    it('a Case Admin\'s clear: one entry, written by the service', async () => {
      const res = await post(CASE_ADMIN, { nCaseid: CASE, nUserid: USER, dAccessEnd: null });
      await flush();
      expect(res.status).toBe(201);
      expect(insertLog).toHaveBeenCalledTimes(1);
      expect((insertLog.mock.calls[0] as any)[0]).toMatchObject({ nMasterid: CASE_ADMIN, jData: { cResult: 'updated', cCode: 'cleared' } });
    });

    it('CaseAdminMiddleware refuses a plain member: one refused entry, code not_case_admin, the SP never runs', async () => {
      const res = await post(MEMBER, { nCaseid: CASE, nUserid: USER, dAccessEnd: '2027-02-01T00:00:00Z' });
      await flush();
      expect(res.status).toBe(403);
      expect(sp).not.toHaveBeenCalled();
      expect(insertLog).toHaveBeenCalledTimes(1);
      expect((insertLog.mock.calls[0] as any)[0]).toMatchObject({
        nMasterid: MEMBER, jData: { nCaseid: CASE, nUserid: USER, dRequested: '2027-02-01T00:00:00Z', cResult: 'refused', cCode: 'not_case_admin' },
      });
    });

    // People card (2026-12-11): a Case Admin without Set access end date is refused before the service, and the refusal
    // is audited with the code the refusal carries.
    it('a Case Admin without Set access end date: one refused entry, code permission_denied, the SP never runs', async () => {
      keysOff = ['people.set_access_end_date'];
      const res = await post(CASE_ADMIN, { nCaseid: CASE, nUserid: USER, dAccessEnd: '2027-02-01T00:00:00Z' });
      await flush();
      expect(res.status).toBe(403);
      expect(res.body).toEqual({ message: 'You do not have permission to set access end dates in this case.', cCode: 'permission_denied', cKey: 'people.set_access_end_date' });
      expect(sp).not.toHaveBeenCalled();
      expect(insertLog).toHaveBeenCalledTimes(1);
      expect((insertLog.mock.calls[0] as any)[0]).toMatchObject({ nMasterid: CASE_ADMIN, jData: { cResult: 'refused', cCode: 'permission_denied' } });
    });

    it('the validation pipe refuses a bad body: one refused entry, code invalid_request', async () => {
      const res = await post(ADMIN, { nCaseid: CASE, nUserid: USER, dAccessEnd: 'tomorrow' });
      await flush();
      expect(res.status).toBe(400);
      expect(sp).not.toHaveBeenCalled();
      expect(insertLog).toHaveBeenCalledTimes(1);
      expect((insertLog.mock.calls[0] as any)[0]).toMatchObject({ nMasterid: ADMIN, jData: { cResult: 'refused', cCode: 'invalid_request', dRequested: '[invalid]' } });
    });

    it('a failing audit write in the middleware does not change the refusal', async () => {
      insertLog.mockRejectedValueOnce(new Error('down'));
      const res = await post(STRANGER, { nCaseid: CASE, nUserid: USER, dAccessEnd: null });
      await flush();
      expect(res.status).toBe(403);
      expect(res.body.message).toBe('Case Admin rights required');
    });
  });
});
