import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as jwt from 'jsonwebtoken';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { IssueController, SETDEFAULT_RETIRED } from './issue.controller';
import { IssueService } from '../../services/issue/issue.service';
import { ExportService } from '../../services/export/export.service';
import { FactService } from '../../services/fact/fact.service';
import { UtilityService } from '../../services/utility/utility.service';
import { RealtimeAuthMiddleware } from '../../middleware/realtime-auth.middleware';

// Finding S2 (Reader card, owner 2026-12-11: retire it): POST issue/setdefault ran et_realtime_handle_issue_detail 'U'
// (the Mark update) with a body that can never name a Mark, so it saved nothing and answered "Updated", and it read the
// colour of any issue by nLID. No client calls it. It now answers 410 and never reaches the database.

const SECRET = 'setdefault-retired-secret';
const ME = '11111111-1111-4111-8111-111111111111';
const SES = '44444444-4444-4444-8444-444444444444';
const IID = '55555555-5555-4555-8555-555555555555';
const OTHER_CASE_ISSUE = '99999999-9999-4999-8999-999999999999';

const db = { executeRef: jest.fn(), rowQuery: jest.fn(), executeQuery: jest.fn() };
const rds = { getValue: jest.fn(async () => JSON.stringify({ id: 'browser-1', a: false })), deleteValue: jest.fn() };

@Module({
  controllers: [IssueController],
  providers: [
    IssueService,
    FactService,
    { provide: UtilityService, useValue: {} },
    { provide: DbService, useValue: db },
    { provide: ExportService, useValue: {} },
    { provide: RedisDbService, useValue: rds },
    { provide: ConfigService, useValue: { get: (k: string) => (k === 'JWT_SECRET' ? SECRET : undefined) } },
  ],
})
class WithAuthModule implements NestModule {
  configure(consumer: MiddlewareConsumer) {
    consumer.apply(RealtimeAuthMiddleware).forRoutes(IssueController);
  }
}

describe('issue/setdefault is retired (finding S2)', () => {
  let app: INestApplication;
  const token = jwt.sign({ userId: ME, broweserId: 'browser-1' }, SECRET);

  beforeAll(async () => {
    const moduleRef = await Test.createTestingModule({ imports: [WithAuthModule] }).compile();
    app = moduleRef.createNestApplication({ logger: false });
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
    await app.init();
  });
  afterAll(async () => { await app?.close(); });
  beforeEach(() => {
    db.executeRef.mockReset().mockResolvedValue({ success: true, data: [[{ msg: 1, message: 'Updated', nIDid: null, cColor: '#ff0000' }]] });
    db.rowQuery.mockReset().mockResolvedValue({ success: true, data: [] });
    db.executeQuery.mockReset().mockResolvedValue({ success: true, data: [] });
  });

  const post = (body: Record<string, unknown>) =>
    request(app.getHttpServer()).post('/issue/setdefault').set('Authorization', `Bearer ${token}`).send(body);

  it('answers 410 with a fixed sentence and never runs the Mark update procedure', async () => {
    const res = await post({ nSesid: SES, nUserid: ME, nLID: IID, jDefault: JSON.stringify([{ nIid: IID }]), cFlag: 'I' });

    expect(res.status).toBe(410);
    expect(res.body).toEqual(expect.objectContaining({ msg: -1, value: SETDEFAULT_RETIRED, message: SETDEFAULT_RETIRED }));
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('gives no colour of another case\'s issue (nLID) and says nothing was updated', async () => {
    const res = await post({ nSesid: SES, nUserid: ME, nLID: OTHER_CASE_ISSUE, jDefault: '[]', cFlag: 'H' });

    expect(res.status).toBe(410);
    expect(JSON.stringify(res.body)).not.toContain('cColor');
    expect(JSON.stringify(res.body)).not.toContain('Updated');
    expect(db.executeRef).not.toHaveBeenCalled();
    expect(db.rowQuery).not.toHaveBeenCalled();
  });

  it('a body naming a Mark is still refused by the request rules before anything runs (400)', async () => {
    const res = await post({ nSesid: SES, nUserid: ME, nLID: IID, jDefault: '[]', cFlag: 'I', nIDid: IID, nCaseid: SES });

    expect(res.status).toBe(400);
    expect(db.executeRef).not.toHaveBeenCalled();
  });
});
