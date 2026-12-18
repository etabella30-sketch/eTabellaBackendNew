/**
 * Owner decision D2 (2026-12-18) over HTTP: GET upload/cleaner/report answers the latest dry-run report of the cleaner
 * of unfinished uploads, to super admins only (req.isAdmin, which the upload app's JwtMiddleware sets from UserMaster).
 * Anyone else, signed in or not, is refused before the report is read. The route only reads: it never starts a run.
 */
import 'reflect-metadata';
import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as jwt from 'jsonwebtoken';
import * as request from 'supertest';
import { UploadCallerMiddleware } from '../../auth/upload-caller.middleware';
import { ChunksUploadService } from '../../services/chunks-upload/chunks-upload.service';
import { UploadCleanerDryRunService } from '../../services/upload-cleaner/upload-cleaner.dry-run.service';
import { UploadCleanerController } from './upload-cleaner.controller';

const SECRET = 'upload-cleaner-http-secret';
const USER = '11111111-1111-4111-8111-111111111111';
const ADMIN = '22222222-2222-4222-8222-222222222222';
const REPORT = { mode: 'dry-run', bNothingRemoved: true, summary: { partFolders: 3 }, uploads: [] };

const dryRun = {
  latestReport: jest.fn(async (): Promise<unknown> => REPORT),
  mode: jest.fn(() => 'dry-run'),
  run: jest.fn(async () => null),
};

/**
 * What the real JwtMiddleware does before the upload app's own middleware (libs/global jwt.middleware.ts): writes the
 * token user into query.nMasterid on a GET and sets req.isAdmin from the database. Here the token's `adm` claim
 * stands for the database's answer; `adm: 'none'` leaves isAdmin unset.
 */
const jwtLikeMiddleware = (req: any, _res: any, next: () => void) => {
  const token = String(req.headers?.authorization ?? '').replace(/^Bearer\s+/i, '');
  try {
    const decoded: any = jwt.verify(token, SECRET);
    if (req.query) req.query.nMasterid = decoded.userId;
    if (decoded.adm !== 'none') req.isAdmin = decoded.adm === true;
  } catch { /* UploadCallerMiddleware answers 401 */ }
  next();
};

@Module({
  controllers: [UploadCleanerController],
  providers: [
    { provide: ConfigService, useValue: { get: (key: string) => ({ JWT_SECRET: SECRET } as Record<string, string>)[key] } },
    { provide: UploadCleanerDryRunService, useValue: dryRun },
    { provide: ChunksUploadService, useValue: { assertChunkWriter: jest.fn() } },
  ],
})
class HarnessModule implements NestModule {
  configure(consumer: MiddlewareConsumer) {
    consumer.apply(jwtLikeMiddleware, UploadCallerMiddleware).forRoutes(UploadCleanerController);
  }
}

const bearer = (userId: string, adm: boolean | 'none') => ({ Authorization: `Bearer ${jwt.sign({ userId, adm }, SECRET)}` });

describe('GET upload/cleaner/report (D2 dry run)', () => {
  let app: INestApplication;
  const get = (headers: Record<string, string> = {}, query: Record<string, string> = {}) =>
    request(app.getHttpServer()).get('/upload/cleaner/report').query(query).set(headers);

  beforeAll(async () => {
    const moduleRef = await Test.createTestingModule({ imports: [HarnessModule] }).compile();
    app = moduleRef.createNestApplication({ logger: false });
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true }));
    await app.init();
  });
  afterAll(async () => { await app?.close(); });
  beforeEach(() => {
    jest.clearAllMocks();
    dryRun.latestReport.mockImplementation(async () => REPORT);
  });

  it('not signed in: refused, the report is not read', async () => {
    const res = await get();
    expect([401, 403]).toContain(res.status);
    expect(dryRun.latestReport).not.toHaveBeenCalled();
  });

  it('a token signed with another secret: refused, the report is not read', async () => {
    const res = await get({ Authorization: `Bearer ${jwt.sign({ userId: ADMIN, adm: true }, 'not-the-secret')}` });
    expect([401, 403]).toContain(res.status);
    expect(dryRun.latestReport).not.toHaveBeenCalled();
  });

  it('a signed-in user who is not a super admin: 403, the report is not read', async () => {
    const res = await get(bearer(USER, false));
    expect(res.status).toBe(403);
    expect(dryRun.latestReport).not.toHaveBeenCalled();
  });

  it('the sign-in check left no admin answer: 403 (never taken as admin)', async () => {
    const res = await get(bearer(USER, 'none'));
    expect(res.status).toBe(403);
    expect(dryRun.latestReport).not.toHaveBeenCalled();
  });

  it('a super admin: 200 with the mode and the latest report; no run is started', async () => {
    const res = await get(bearer(ADMIN, true));
    expect(res.status).toBe(200);
    expect(res.body).toEqual({ mode: 'dry-run', report: REPORT });
    expect(dryRun.run).not.toHaveBeenCalled();
  });

  it('a super admin, no report yet: 200 with report null', async () => {
    dryRun.latestReport.mockImplementation(async () => null);
    const res = await get(bearer(ADMIN, true));
    expect(res.status).toBe(200);
    expect(res.body).toEqual({ mode: 'dry-run', report: null });
  });

  it('a query cannot start a run: whatever is sent, the route only reads the latest report', async () => {
    const res = await get(bearer(ADMIN, true), { run: 'now', mode: 'on' });
    expect(res.status).toBe(200);
    expect(dryRun.run).not.toHaveBeenCalled();
    expect(dryRun.latestReport).toHaveBeenCalledTimes(1);
  });
});
