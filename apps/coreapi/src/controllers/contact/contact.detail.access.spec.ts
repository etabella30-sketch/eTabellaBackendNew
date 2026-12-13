import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import { EventLogService } from '@app/global/utility/event-log/event-log.service';
import {
    ADMIN, bearer, CASE_A, CASE_B, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { passPresentationCard } from '@app/global/testing/presentation-card-pass';
import { ContactModule } from '../../modules/contact/contact.module';
import { ContactService } from '../../services/contact/contact.service';
import { ContactController } from './contact.controller';

/*
 * GET /contact/getcontactdetail hands nContactid to public.et_contact_detail, which answers the contact's name, role,
 * company, e-mail, phone and notes by the id alone, in whatever case it is; its LogInterceptor then writes an event-log
 * row for the caller. Harness: ContactModule's own wiring (JwtMiddleware on ContactController), the real controller,
 * service and LogInterceptor, main.ts' pipe and filter; Redis, the database, the event log and the access-limit gate
 * are stand-ins. Rule: contactdelete's (CASE_OBJECTS_ACCESS_SQL.contact): a platform admin or an active member of the
 * contact's case; a refused request runs no SP and writes no log row.
 */

const C_A = 'c0000000-0000-4000-8000-00000000000a';
const C_B = 'c0000000-0000-4000-8000-00000000000b';
const C_NONE = 'c0000000-0000-4000-8000-00000000000e'; // a contact with no case
const C_UNKNOWN = 'c0000000-0000-4000-8000-00000000000f';

const world = caseObjectWorld({ contact: { [C_A]: CASE_A, [C_B]: CASE_B, [C_NONE]: null } });
const DETAIL = { nContactid: C_A, cFname: 'Ann', cLname: 'Lee', cEmail: 'ann@example.org' };
// The Presentation card (ContactModule's wiring since 2026-12-13) lets every request through here: this spec tests V7.
const db = { rowQuery: passPresentationCard(world.rowQuery), executeRef: jest.fn(async (..._args: any[]) => ({ success: true, data: [[DETAIL]] })) };
const eventLog = { insertLog: jest.fn(async (..._args: any[]) => undefined) };

@Module({
    controllers: [ContactController],
    providers: [
        ContactService,
        { provide: DbService, useValue: db },
        { provide: CaseAccessGateService, useValue: world.gate },
        { provide: RedisDbService, useValue: world.rds },
        { provide: ConfigService, useValue: jwtConfig },
        { provide: EventLogService, useValue: eventLog }, // the route's own LogInterceptor
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (ContactModule.prototype as any).configure.call(this, consumer);
    }
}

const REFUSED = { msg: -1, value: 'You are not permitted to read this contact' };
const REQUIRED = { msg: -1, value: 'A contact id is required' };

describe('GET /contact/getcontactdetail: only an active member of the contact\'s case (or a platform admin) reads it', () => {
    let app: INestApplication;
    const saved = process.env.CASE_ACCESS_ENFORCE;
    const detail = (user: string, query: Record<string, string>) =>
        request(app.getHttpServer()).get('/contact/getcontactdetail').query(query).set(bearer(user));

    beforeAll(async () => {
        jest.spyOn(console, 'log').mockImplementation(() => undefined);
        jest.spyOn(console, 'error').mockImplementation(() => undefined);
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

    beforeEach(() => {
        jest.clearAllMocks();
        process.env.CASE_ACCESS_ENFORCE = 'true';
    });

    afterEach(() => {
        if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    });

    it('refuses a member of another case, an inactive team row, an unknown and a caseless contact: 403, no SP, no log row', async () => {
        for (const [user, nContactid] of [[STRANGER, C_A], [INACTIVE, C_A], [MEMBER, C_B], [MEMBER, C_UNKNOWN], [MEMBER, C_NONE]] as const) {
            const res = await detail(user, { nContactid });
            expect({ user, nContactid, status: res.status }).toEqual({ user, nContactid, status: 403 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
            expect(JSON.stringify(res.body)).not.toContain('ann@example.org');
        }
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(eventLog.insertLog).not.toHaveBeenCalled();
    });

    it('serves an active member of the contact\'s case, with the same SP arguments and log row as before', async () => {
        const res = await detail(MEMBER, { nContactid: C_A });
        expect(res.status).toBe(200);
        expect(res.body).toEqual(DETAIL);
        expect(db.executeRef.mock.calls).toEqual([['contact_detail', { nContactid: C_A, nMasterid: MEMBER }]]);
        expect(world.lookups()).toEqual([['contact', MEMBER, [C_A]]]);
        expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
        await new Promise((resolve) => setImmediate(resolve));
        expect(eventLog.insertLog).toHaveBeenCalledTimes(1);
    });

    it('refuses an ended member with the access-limit 403: no SP, no log row', async () => {
        const res = await detail(ENDED, { nContactid: C_A });
        expect(res.status).toBe(403);
        expect(JSON.parse(res.body.detailedError)).toMatchObject({ cCode: 'case_access_ended', nCaseid: CASE_A });
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(eventLog.insertLog).not.toHaveBeenCalled();
    });

    it('serves a platform admin in any case, the access limit not asked', async () => {
        expect((await detail(ADMIN, { nContactid: C_B })).status).toBe(200);
        expect(world.gate.check).not.toHaveBeenCalled();
    });

    it('answers 400 for a missing or malformed contact id and looks nothing up', async () => {
        for (const query of [{}, { nContactid: '' }, { nContactid: '0' }, { nContactid: 'abc' }]) {
            const res = await detail(MEMBER, query);
            expect({ query, status: res.status }).toEqual({ query, status: 400 });
        }
        expect(JSON.parse((await detail(MEMBER, { nContactid: '' })).body.detailedError)).toEqual(REQUIRED);
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(world.lookups()).toEqual([]);
        expect(eventLog.insertLog).not.toHaveBeenCalled();
    });

    it('a failed look-up is a 500 with no database text: no SP, no log row', async () => {
        world.failNext();
        const res = await detail(MEMBER, { nContactid: C_A });
        expect(res.status).toBe(500);
        expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to this case' });
        expect(JSON.stringify(res.body)).not.toMatch(/ECONNREFUSED|secret_table|select/i);
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(eventLog.insertLog).not.toHaveBeenCalled();
    });

    it('checks the token user, whatever nMasterid the query carries', async () => {
        expect((await detail(STRANGER, { nContactid: C_A, nMasterid: MEMBER })).status).toBe(403);
        expect((await detail(MEMBER, { nContactid: C_A, nMasterid: STRANGER })).status).toBe(200);
        expect(db.executeRef.mock.calls).toEqual([['contact_detail', { nContactid: C_A, nMasterid: MEMBER }]]);
    });
});
