import { INestApplication, MiddlewareConsumer, Module, NestModule, ValidationPipe } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Test } from '@nestjs/testing';
import * as request from 'supertest';
import { DbService } from '@app/global/db/pg/db.service';
import { CaseAccessGateService } from '@app/global/case-access';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import {
    ADMIN, bearer, CASE_A, CASE_B, caseObjectWorld, ENDED, INACTIVE, jwtConfig, MEMBER, STRANGER,
} from '@app/global/testing/case-object-world';
import { SetupModule } from '../../modules/setup/setup.module';
import { SetupService } from '../../services/setup/setup.service';
import { UtilityService } from '../../utility/utility.service';
import { SetupController } from './setup.controller';

/*
 * DELETE present/setup/scheduleDelete (presentation app) hands { nPCid, nMasterid } to
 * present.et_present_schedule_delete, which marks the presentation schedule row present."PMContact" nPCid deleted
 * (dDelDt = now()) by nPCid alone, whatever case it is in. Harness: SetupModule's own middleware wiring (JwtMiddleware
 * on SetupController), the real controller and SetupService, main.ts' pipe and filter; Redis, the database and the
 * access-limit gate are stand-ins.
 * Rule (no guarded write route exists in the presentation app to copy, so the plan's minimum): a platform admin or an
 * active member of the schedule's case (PMContact.nCaseid); then the access limit.
 */

const S_A = 'd1000000-0000-4000-8000-00000000000a'; // a schedule row of CASE_A
const S_B = 'd1000000-0000-4000-8000-00000000000b';
const S_NONE = 'd1000000-0000-4000-8000-00000000000e'; // a schedule row with no case
const S_UNKNOWN = 'd1000000-0000-4000-8000-00000000000f';

const world = caseObjectWorld({ presentSchedule: { [S_A]: CASE_A, [S_B]: CASE_B, [S_NONE]: null } });
const db = {
    rowQuery: world.rowQuery,
    executeRef: jest.fn(async (..._args: any[]) => ({ success: true, data: [[{ msg: 1, value: 'schedule deleted' }]] })),
};

@Module({
    controllers: [SetupController],
    providers: [
        SetupService,
        { provide: UtilityService, useValue: {} },
        { provide: DbService, useValue: db },
        { provide: CaseAccessGateService, useValue: world.gate },
        { provide: RedisDbService, useValue: world.rds },
        { provide: ConfigService, useValue: jwtConfig },
    ],
})
class HarnessModule implements NestModule {
    configure(consumer: MiddlewareConsumer) {
        (SetupModule.prototype as any).configure.call(this, consumer);
    }
}

const REFUSED = { msg: -1, value: 'You are not permitted to delete this schedule' };

describe('DELETE present/setup/scheduleDelete: only an active member of the schedule\'s case (or a platform admin) deletes it', () => {
    let app: INestApplication;
    const saved = process.env.CASE_ACCESS_ENFORCE;
    const del = (user: string, body: Record<string, unknown>) =>
        request(app.getHttpServer()).delete('/present/setup/scheduleDelete').set(bearer(user)).send(body);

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

    it('refuses a member of another case, an inactive team row, an unknown schedule and a schedule with no case: 403, nothing deleted', async () => {
        for (const [user, nPCid] of [[STRANGER, S_A], [INACTIVE, S_A], [MEMBER, S_B], [MEMBER, S_UNKNOWN], [MEMBER, S_NONE]]) {
            const res = await del(user, { nPCid });
            expect({ user, nPCid, status: res.status }).toEqual({ user, nPCid, status: 403 });
            expect(JSON.parse(res.body.detailedError)).toEqual(REFUSED);
        }
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('deletes the schedule for an active member of its case, with the same SP arguments as before', async () => {
        const res = await del(MEMBER, { nPCid: S_A });
        expect(res.status).toBe(200);
        expect(res.body).toEqual({ msg: 1, value: 'schedule deleted' });
        expect(db.executeRef.mock.calls).toEqual([['present_schedule_delete', { nPCid: S_A, nMasterid: MEMBER }, 'present']]);
        expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it('refuses an ended member with the access-limit 403 and deletes nothing', async () => {
        const res = await del(ENDED, { nPCid: S_A });
        expect(res.status).toBe(403);
        expect(JSON.parse(res.body.detailedError)).toMatchObject({ cCode: 'case_access_ended', nCaseid: CASE_A });
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('deletes any case\'s schedule for a platform admin, without asking the access-limit gate', async () => {
        for (const nPCid of [S_A, S_B]) expect((await del(ADMIN, { nPCid })).status).toBe(200);
        expect(db.executeRef.mock.calls).toEqual([
            ['present_schedule_delete', { nPCid: S_A, nMasterid: ADMIN }, 'present'],
            ['present_schedule_delete', { nPCid: S_B, nMasterid: ADMIN }, 'present'],
        ]);
        expect(world.gate.check).not.toHaveBeenCalled();
    });

    it('answers 400 for a malformed, nil or missing schedule id, and looks nothing up', async () => {
        for (const nPCid of ['not-a-uuid', '00000000-0000-0000-0000-000000000000', undefined, null]) {
            const res = await del(MEMBER, { nPCid });
            expect({ nPCid, status: res.status }).toEqual({ nPCid, status: 400 });
        }
        expect(db.executeRef).not.toHaveBeenCalled();
        expect(world.lookups()).toEqual([]);
    });

    it('a failed look-up is a 500 with no database text, and deletes nothing', async () => {
        world.failNext();
        const res = await del(MEMBER, { nPCid: S_A });
        expect(res.status).toBe(500);
        expect(JSON.parse(res.body.detailedError)).toEqual({ msg: -1, value: 'Could not check access to this case' });
        expect(JSON.stringify(res.body)).not.toMatch(/ECONNREFUSED|secret_table|select/i);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('checks the token user, whatever user id the body carries', async () => {
        expect((await del(STRANGER, { nPCid: S_A, nMasterid: MEMBER })).status).toBe(403);
        expect(db.executeRef).not.toHaveBeenCalled();
        expect((await del(MEMBER, { nPCid: S_A, nMasterid: STRANGER })).status).toBe(200);
        expect(db.executeRef.mock.calls).toEqual([['present_schedule_delete', { nPCid: S_A, nMasterid: MEMBER }, 'present']]);
        expect(world.lookups()).toEqual([['presentSchedule', STRANGER, [S_A]], ['presentSchedule', MEMBER, [S_A]]]);
    });
});
