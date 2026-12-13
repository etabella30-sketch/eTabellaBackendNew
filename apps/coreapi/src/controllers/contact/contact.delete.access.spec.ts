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
    ADMIN, bearer, CASE_A, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { passPresentationCard } from '@app/global/testing/presentation-card-pass';
import { ContactModule } from '../../modules/contact/contact.module';
import { ContactService } from '../../services/contact/contact.service';
import { ContactController } from './contact.controller';

/*
 * POST /contact/contactdelete hands the body to public.et_contactbuilder, which (permission 'D') hard-deletes the
 * contact's BDContacts, FMContact and ContactMaster rows by nContactid alone, in whatever case the contact is (and,
 * permission 'E', overwrites it). The harness is ContactModule's own wiring (JwtMiddleware on ContactController), the
 * real controller and service, and main.ts' global pipe and filter; only Redis, the database and the access-limit gate
 * are stand-ins. Rule: the token user must be a platform admin or an active member of the contact's case
 * (ContactMaster.nCaseid), and with the access limit on their access to it must not have ended.
 */

const C_A = 'c0000000-0000-4000-8000-00000000000a'; // a contact of CASE_A
const C_B = 'c0000000-0000-4000-8000-00000000000b'; // a contact of CASE_B
const C_NONE = 'c0000000-0000-4000-8000-00000000000e'; // a contact with no case
const C_UNKNOWN = 'c0000000-0000-4000-8000-00000000000f';

const world = caseObjectWorld({ contact: { [C_A]: CASE_A, [C_B]: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', [C_NONE]: null } });
// The Presentation card (ContactModule's wiring since 2026-12-13) lets every request through here: this spec tests V7.
const db = { rowQuery: passPresentationCard(world.rowQuery), executeRef: jest.fn(async () => ({ success: true, data: [[{ msg: 1, value: 'Contact Deleted' }]] })) };

@Module({
    controllers: [ContactController],
    providers: [
        ContactService,
        { provide: DbService, useValue: db },
        { provide: CaseAccessGateService, useValue: world.gate },
        { provide: RedisDbService, useValue: world.rds },
        { provide: ConfigService, useValue: jwtConfig },
        { provide: EventLogService, useValue: { log: jest.fn() } }, // LogInterceptor on the contact read routes
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (ContactModule.prototype as any).configure.call(this, consumer);
    }
}

const REFUSED = { msg: -1, value: 'You are not permitted to delete this contact' };

describe('POST /contact/contactdelete: only an active member of the contact\'s case (or a platform admin) deletes it', () => {
    let app: INestApplication;
    const saved = process.env.CASE_ACCESS_ENFORCE;
    const del = (user: string, body: Record<string, unknown>) =>
        request(app.getHttpServer()).post('/contact/contactdelete').set(bearer(user)).send(body);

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

    it('refuses a member of another case, an inactive team row, an unknown contact and a contact with no case: 403, nothing deleted', async () => {
        for (const [user, nContactid] of [[STRANGER, C_A], [INACTIVE, C_A], [MEMBER, C_B], [MEMBER, C_UNKNOWN], [MEMBER, C_NONE]]) {
            const res = await del(user, { nContactid, permission: 'D' });
            expect({ user, nContactid, status: res.status }).toEqual({ user, nContactid, status: 403 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
        }
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('deletes for an active member of the contact\'s case, with the same SP arguments as before', async () => {
        const res = await del(MEMBER, { nContactid: C_A, permission: 'D' });
        expect(res.status).toBe(201);
        expect(res.body).toEqual({ msg: 1, value: 'Contact Deleted' });
        expect(db.executeRef.mock.calls).toEqual([['contactbuilder', { nContactid: C_A, permission: 'D', nMasterid: MEMBER }]]);
        expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it('refuses an ended member with the access-limit 403 and deletes nothing', async () => {
        const res = await del(ENDED, { nContactid: C_A, permission: 'D' });
        expect(res.status).toBe(403);
        expect(JSON.parse(res.body.detailedError)).toEqual({ message: 'Your access to this case has ended.', cCode: 'case_access_ended', nCaseid: CASE_A });
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('deletes for a platform admin in any case, without asking the access-limit gate', async () => {
        for (const nContactid of [C_A, C_B, C_NONE]) {
            expect((await del(ADMIN, { nContactid, permission: 'D' })).status).toBe(201);
        }
        expect(db.executeRef).toHaveBeenCalledTimes(3);
        expect(world.gate.check).not.toHaveBeenCalled();
    });

    it('answers 400 for a malformed, nil or missing contact id, and looks nothing up', async () => {
        for (const nContactid of ['not-a-uuid', '00000000-0000-0000-0000-000000000000', undefined, null, '']) {
            const res = await del(MEMBER, { nContactid, permission: 'D' });
            expect({ nContactid, status: res.status }).toEqual({ nContactid, status: 400 });
        }
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(world.lookups()).toEqual([]);
    });

    it('a failed look-up is a 500 with no database text, and deletes nothing', async () => {
        world.failNext();
        const res = await del(MEMBER, { nContactid: C_A, permission: 'D' });
        expect(res.status).toBe(500);
        expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to this case' });
        expect(JSON.stringify(res.body)).not.toMatch(/ECONNREFUSED|secret_table|select/i);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('checks the token user, whatever user id the body carries', async () => {
        expect((await del(STRANGER, { nContactid: C_A, permission: 'D', nMasterid: MEMBER })).status).toBe(403);
        expect(db.executeRef).not.toHaveBeenCalled();
        expect((await del(MEMBER, { nContactid: C_A, permission: 'D', nMasterid: STRANGER })).status).toBe(201);
        expect(db.executeRef.mock.calls).toEqual([['contactbuilder', { nContactid: C_A, permission: 'D', nMasterid: MEMBER }]]);
        expect(world.lookups()).toEqual([['contact', STRANGER, [C_A]], ['contact', MEMBER, [C_A]]]);
    });

    it('the overwrite form (permission E through this route) is gated the same way', async () => {
        expect((await del(STRANGER, { nContactid: C_A, permission: 'E' })).status).toBe(403);
        expect(db.executeRef).not.toHaveBeenCalled();
    });
});
