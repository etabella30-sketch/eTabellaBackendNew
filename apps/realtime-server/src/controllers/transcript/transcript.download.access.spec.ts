import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as jwt from 'jsonwebtoken';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { TranscriptModule } from '../../modules/transcript/transcript.module';
import { ExporttranscriptService } from '../../services/exporttranscript/exporttranscript.service';
import { GenerateWordIndexService } from '../../services/exporttranscript/generate_word_index/generate_word_index.service';
import { TranscriptService } from '../../services/transcript/transcript.service';
import { TranscriptpublishService } from '../../services/transcript/transcript_publish.service';
import { TranscriptController } from './transcript.controller';

/*
 * GET transcript/download streams REALTIME_PATH/exports/<cPath>. Its only callers are the admin transcript screens
 * (3.0 admin RT Production, rt-production.facade.ts:2328; legacy admin transcript table, transcript-table.component.ts:130),
 * fetching the .docx that the admin-only POST transcript/html-file-to-doc-stream writes there under a timestamp name
 * (<epoch>.docx) that ties it to no case or session. Before Task 18 any signed-in user could read any file of that
 * folder. Rule under test: global admins only (the transcript-production rule of get_field_data / case_combo), and
 * only a plain file name. Run through TranscriptModule's own middleware wiring and the global pipe and filter.
 */

const SECRET = 'transcript-download-secret';
const MEMBER = '11111111-1111-4111-8111-111111111111'; // a case member, not a platform admin
const ADMIN = '22222222-2222-4222-8222-222222222222';
const SES = '5e5e5e5e-0000-4000-8000-000000000001';
const BROWSERS: Record<string, { id: string; a: boolean }> = { [MEMBER]: { id: 'b-member', a: false }, [ADMIN]: { id: 'b-admin', a: true } };

const exportS = { downloadFile: jest.fn(async (cPath: string, res: any) => { res.status(200).send({ served: cPath }); }) };
const db = { rowQuery: jest.fn(async () => ({ success: true, data: [] })), executeRef: jest.fn(async () => ({ success: true, data: [] })) };
const rds = { getValue: jest.fn(async (key: string) => JSON.stringify(BROWSERS[key.replace('user/', '')] ?? null)), deleteValue: jest.fn() };

@Module({
  controllers: [TranscriptController],
  providers: [
    { provide: TranscriptService, useValue: {} },
    { provide: ExporttranscriptService, useValue: exportS },
    { provide: GenerateWordIndexService, useValue: {} },
    { provide: TranscriptpublishService, useValue: {} },
    { provide: DbService, useValue: db },
    { provide: RedisDbService, useValue: rds },
    { provide: ConfigService, useValue: { get: (k: string) => (k === 'JWT_SECRET' ? SECRET : undefined) } },
  ],
})
class HarnessModule implements NestModule {
  configure(consumer: MiddlewareConsumer) {
    // TranscriptModule's own wiring: RealtimeAuthInjectMiddleware on TranscriptController, then the admin-write gate.
    (TranscriptModule.prototype as any).configure.call(this, consumer);
  }
}

const bearer = (u: string) => ({ Authorization: `Bearer ${jwt.sign({ userId: u, broweserId: BROWSERS[u].id }, SECRET)}` });
const DOCX = '1748868724854.docx';

describe('GET transcript/download: global admins only, plain file names only', () => {
  let app: INestApplication;
  const http = () => request(app.getHttpServer());
  const dl = (cPath: string, u?: string, extra = '') => {
    const r = http().get(`/transcript/download?cPath=${encodeURIComponent(cPath)}${extra}`);
    return u ? r.set(bearer(u)) : r;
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
  });

  beforeEach(() => jest.clearAllMocks());

  it('refuses a signed-in user who is not a platform admin (403), whatever the file, and reads nothing', async () => {
    for (const cPath of [DOCX, `s_${SES}.pdf`, `t_${SES}_1.pdf`, 'index.pdf']) {
      const res = await dl(cPath, MEMBER);
      expect({ cPath, status: res.status }).toEqual({ cPath, status: 403 });
      expect(JSON.parse(res.body.detailedError).message).toBe('You are not permitted to download this file');
      expect(JSON.stringify(res.body)).not.toContain(cPath);
    }
    expect(exportS.downloadFile).not.toHaveBeenCalled();
  });

  it('serves a platform admin with the same service arguments as before', async () => {
    const res = await dl(DOCX, ADMIN);
    expect(res.status).toBe(200);
    expect(res.body).toEqual({ served: DOCX });
    expect(exportS.downloadFile).toHaveBeenCalledTimes(1);
    expect(exportS.downloadFile).toHaveBeenCalledWith(DOCX, expect.anything());
  });

  it('answers 400 for anything but a plain file name (traversal, encoded, backslash, absolute, folders), even to an admin', async () => {
    const names = [
      '', '..', '.', '../x.docx', '../../etc/passwd', '..\\x.docx', 'a\\b.docx', 'exports/1.docx', '/etc/passwd',
      'C:\\Windows\\win.ini', '\\\\server\\share\\x.docx', '.env', 'x.docx\u0000.txt', 'x..docx', '%2e%2e%2fx.docx',
      `${'a'.repeat(201)}.docx`,
    ];
    for (const u of [MEMBER, ADMIN]) {
      for (const cPath of names) {
        const res = await dl(cPath, u);
        expect({ u, cPath, status: res.status }).toEqual({ u, cPath, status: 400 });
        expect(res.body).toEqual({ message: 'Invalid file path' });
      }
      // Sent percent-encoded once (Express decodes the query once) and twice.
      for (const raw of ['%2E%2E%2Fx.docx', '%252E%252E%252Fx.docx', '..%5Cx.docx']) {
        const res = await http().get(`/transcript/download?cPath=${raw}`).set(bearer(u));
        expect({ u, raw, status: res.status }).toEqual({ u, raw, status: 400 });
      }
    }
    expect(exportS.downloadFile).not.toHaveBeenCalled();
  });

  it('decides on the token user, never the nMasterid the query names', async () => {
    const res = await dl(DOCX, MEMBER, `&nMasterid=${ADMIN}`);
    expect(res.status).toBe(403);
    expect(exportS.downloadFile).not.toHaveBeenCalled();
  });

  it('refuses a request with no token, and serves nothing when the session store cannot be read', async () => {
    expect((await dl(DOCX)).status).toBe(403);
    rds.getValue.mockRejectedValueOnce(new Error('redis down'));
    const res = await dl(DOCX, ADMIN);
    expect(res.status).toBe(401);
    expect(JSON.stringify(res.body)).not.toContain('redis down');
    expect(exportS.downloadFile).not.toHaveBeenCalled();
  });
});
