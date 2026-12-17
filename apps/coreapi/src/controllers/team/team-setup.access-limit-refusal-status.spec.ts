import 'reflect-metadata';
import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { EventLogService } from '@app/global/utility/event-log/event-log.service';
import { PasswordHashService } from '@app/global/utility/cryptography/password-hash.service';
import { ADMIN, bearer, CASE_ADMIN, caseObjectWorld, jwtConfig } from '@app/global/testing/case-object-world';
import { TeamSetupController } from './team-setup.controller';
import { TeamSetupService } from '../../services/team/team-setup/team-setup.service';
import { TeamSetupModule } from '../../modules/team/team-setup.module';
import { ACCESS_LIMIT_FORBIDDEN_REFUSALS, ACCESS_LIMIT_OLD_SQL } from '../../services/team/team-setup/access-limit-audit';

/*
 * Task 30 R3 (FAIL 3): a refusal of et_case_accesslimit_set that is about RIGHTS ("A case admin cannot limit another case
 * admin" and the other sentences below) answers HTTP 403 with the same body as before ({ msg: -1, value }), not 201.
 * 'Invalid date' is an input error, not a refusal of rights: it keeps its answer. The audit entry is still written once,
 * by the service (AccessLimitAuditMiddleware writes none for this request).
 */
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const USER = '11111111-1111-4111-8111-111111111111';

describe('POST team-setup/accesslimit: a refusal of rights is HTTP 403 with the same body (Task 30 R3)', () => {
  let app: INestApplication;
  const world = caseObjectWorld({});
  const insertLog = jest.fn(async () => [[{ nLogid: 'x' }]]);
  const sp = jest.fn();
  const rowQuery = jest.fn(async (sql: string, params: any[]) => {
    if (/"nRoleid" = \$3/.test(sql)) return { success: true, data: params[1] === CASE_ADMIN ? [{ '?column?': 1 }] : [] };
    // People card (2026-12-11): the Case Admin has View case and Set access end date on.
    if (/et_my_case_allows/.test(sql)) return { success: true, data: [{ ok: true }] };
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
  const answer = (row: object) => sp.mockResolvedValueOnce({ success: true, data: [[row]] });

  beforeAll(async () => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    const moduleRef = await Test.createTestingModule({ imports: [HarnessModule] }).compile();
    app = moduleRef.createNestApplication({ logger: false });
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
    app.useGlobalFilters(new HttpErrorFilter());
    await app.init();
  });
  afterAll(async () => { await app?.close(); jest.restoreAllMocks(); });
  beforeEach(() => { insertLog.mockClear(); sp.mockReset(); });

  it('the rights refusals are exactly the five sentences of the SP', () => {
    expect([...ACCESS_LIMIT_FORBIDDEN_REFUSALS].sort()).toEqual([
      'A case admin cannot limit another case admin', 'Cannot limit yourself', 'Not a member', 'Not allowed', 'Super admin cannot be limited',
    ]);
  });

  it.each([
    ['A case admin cannot limit another case admin', 'target_case_admin'],
    ['Not allowed', 'not_allowed'],
    ['Not a member', 'not_member'],
    ['Super admin cannot be limited', 'target_super_admin'],
    ['Cannot limit yourself', 'self'],
  ])('"%s": 403, body { msg: -1, value } unchanged, one audit entry (%s)', async (value, cCode) => {
    answer({ msg: -1, value });
    const res = await post(CASE_ADMIN, { nCaseid: CASE, nUserid: USER, dAccessEnd: '2027-02-01T00:00:00Z' });
    await flush();
    expect(res.status).toBe(403);
    expect(res.body).toEqual({ msg: -1, value });
    expect(insertLog).toHaveBeenCalledTimes(1);
    expect((insertLog.mock.calls[0] as any)[0]).toMatchObject({ jData: { cResult: 'refused', cCode } });
  });

  it('the SP\'s "Invalid date" keeps its answer (input, not rights): 201 { msg: -1, value }', async () => {
    answer({ msg: -1, value: 'Invalid date' });
    const res = await post(ADMIN, { nCaseid: CASE, nUserid: USER, dAccessEnd: '2027-02-01T00:00:00Z' });
    expect(res.status).toBe(201);
    expect(res.body).toEqual({ msg: -1, value: 'Invalid date' });
  });

  it('a success is unchanged: 201 with the row', async () => {
    answer({ msg: 1, value: 'Updated', dAccessEnd: null });
    const res = await post(CASE_ADMIN, { nCaseid: CASE, nUserid: USER, dAccessEnd: null });
    await flush();
    expect(res.status).toBe(201);
    expect(res.body).toEqual({ msg: 1, value: 'Updated', dAccessEnd: null });
    expect(insertLog).toHaveBeenCalledTimes(1);
  });

  it('a database failure is unchanged: 201 { msg: -1 } (not a refusal of rights)', async () => {
    sp.mockResolvedValueOnce({ success: false, error: 'x' });
    const res = await post(CASE_ADMIN, { nCaseid: CASE, nUserid: USER, dAccessEnd: null });
    expect(res.status).toBe(201);
    expect(res.body).toEqual({ msg: -1, value: 'Could not save the access limit' });
  });
});
