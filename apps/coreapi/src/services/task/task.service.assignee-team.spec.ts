import { BadRequestException, InternalServerErrorException, Logger } from '@nestjs/common';
import { TaskService } from './task.service';
import { TaskController } from '../../controllers/task/task.controller';
import { TASK_ACCESS_SQL, TASK_ASSIGNABLE_SQL, TASK_ASSIGNEE_OUTSIDE_TEAM, TASK_CREATE_ACCESS_SQL, assignableTaskUsers } from './task-access';

/*
 * Workspace card W1 (plan 2026-12-13-workspace-card, owner D5 (a)): a task may be given only to active members of the
 * caller's own team on the case (a super admin with no active team row: any active member). The rule is the owner's
 * team rule (nothing crosses teams). Only the people a request ADDS are checked: an assignee the task already has stays.
 */
const ME = '11111111-1111-4111-8111-111111111111';
const MATE = '22222222-2222-4222-8222-222222222222';
const STRANGER = '33333333-3333-4333-8333-333333333333';
const LEGACY = '55555555-5555-4555-8555-555555555555';
const CASE = '44444444-4444-4444-8444-444444444444';
const STORED_CASE = '66666666-6666-4666-8666-666666666666';
const TASK = '99999999-9999-4999-8999-999999999999';

function build(opts: { assignable?: string[]; failAssignable?: boolean; stored?: string[] } = {}) {
    const db = {
        executeRef: jest.fn(async (name: string) => {
            if (name === 'task_insert') return { success: true, data: [[{ msg: 1, value: 'Created', nTaskid: TASK }]] };
            if (name.startsWith('task_insert_assign')) return { success: true, data: [[{ msg: 1, value: 'Assigned', jNotify: [] }]] };
            return { success: true, data: [[{ msg: 1 }]] };
        }),
        rowQuery: jest.fn(async (text: string, params: any[]) => {
            if (text === TASK_CREATE_ACCESS_SQL) return { success: true, data: [{ bAllowed: true }] };
            if (text === TASK_ACCESS_SQL) {
                return { success: true, data: [{ bAdmin: false, bMember: true, bCreator: true, bAssignee: false, nCaseid: STORED_CASE, jAssignees: opts.stored ?? [LEGACY] }] };
            }
            if (text === TASK_ASSIGNABLE_SQL) {
                if (opts.failAssignable) return { success: false, error: 'connect ECONNREFUSED 10.0.0.9 select * from secret' };
                return { success: true, data: (params[2] as string[]).filter((id) => (opts.assignable ?? [ME, MATE]).includes(id)).map((nUserid) => ({ nUserid })) };
            }
            throw new Error(`unexpected query ${text}`);
        }),
    };
    const svc = new TaskService(db as any, { sendNotification: jest.fn() } as any);
    return { svc, db, ctrl: new TaskController(svc) };
}
const assignableCalls = (db: { rowQuery: jest.Mock }) => db.rowQuery.mock.calls.filter((c) => c[0] === TASK_ASSIGNABLE_SQL).map((c) => c[1]);
const spCalls = (db: { executeRef: jest.Mock }) => db.executeRef.mock.calls.map((c) => c[0]);

const body = (over: Record<string, any>) => ({
    nTaskid: TASK, cSubject: 'S', cDesc: 'D', jEmailnotify: '{}', nPriority: 3, nProgress: 0, nStatus: 238, jTimeline: '{}',
    cTasktype: 'F', jReminder: '[]', permission: 'N', nCaseid: CASE, nMasterid: ME, dReminderDt: '', ...over,
}) as any;
const ids = (...u: string[]) => JSON.stringify(u);
const objects = (...u: string[]) => JSON.stringify(u.map((nUserid) => ({ nUserid, bCanComment: true, bCanEdit: false })));

const BUILDERS = [
    { name: 'task/taskBuilder', call: (c: TaskController, b: any) => c.getCreate(b), list: ids },
    { name: 'task/taskBuilder/v2', call: (c: TaskController, b: any) => c.taskBuilder(b), list: objects },
];

describe('coreapi task assignees stay in the caller\'s team (Workspace card W1)', () => {
    beforeEach(() => jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined));
    afterEach(() => jest.restoreAllMocks());

    describe.each(BUILDERS)('$name', (b) => {
        it('a new task naming someone outside the caller\'s team: 400, nothing written', async () => {
            const { ctrl, db } = build();
            const refused = b.call(ctrl, body({ jUsers: b.list(MATE, STRANGER) }));
            await expect(refused).rejects.toBeInstanceOf(BadRequestException);
            await expect(refused).rejects.toMatchObject({ response: { msg: -1, value: TASK_ASSIGNEE_OUTSIDE_TEAM } });
            expect(TASK_ASSIGNEE_OUTSIDE_TEAM).toBe('You can only assign people of your team on this case');
            expect(assignableCalls(db)).toEqual([[CASE, ME, [MATE, STRANGER]]]);
            expect(spCalls(db)).toEqual([]);
        });

        it('a new task for the caller alone asks nothing; for a team mate it is written', async () => {
            const alone = build();
            await b.call(alone.ctrl, body({ jUsers: b.list(ME) }));
            expect(assignableCalls(alone.db)).toEqual([]);
            expect(spCalls(alone.db)).toContain('task_insert');
            const mate = build();
            await b.call(mate.ctrl, body({ jUsers: b.list(ME.toUpperCase(), MATE) }));
            expect(assignableCalls(mate.db)).toEqual([[CASE, ME, [MATE]]]);
            expect(spCalls(mate.db)).toContain('task_insert');
        });

        it('an edit checks only the people it adds, in the task\'s stored case: a stored assignee outside the team stays', async () => {
            const keep = build({ stored: [LEGACY] });
            await b.call(keep.ctrl, body({ permission: 'E', jUsers: b.list(LEGACY) }));
            expect(assignableCalls(keep.db)).toEqual([]);
            const add = build({ stored: [LEGACY] });
            await expect(b.call(add.ctrl, body({ permission: 'E', jUsers: b.list(LEGACY, STRANGER) }))).rejects.toBeInstanceOf(BadRequestException);
            expect(assignableCalls(add.db)).toEqual([[STORED_CASE, ME, [STRANGER]]]);
            expect(spCalls(add.db)).toEqual([]);
        });

        it('a failed look-up writes nothing and shows no database text', async () => {
            const { ctrl, db } = build({ failAssignable: true });
            const failed = b.call(ctrl, body({ jUsers: b.list(MATE) }));
            await expect(failed).rejects.toBeInstanceOf(InternalServerErrorException);
            await failed.catch((e: any) => expect(JSON.stringify(e.getResponse())).not.toContain('ECONNREFUSED'));
            expect(spCalls(db)).toEqual([]);
        });
    });

    it('a jUsers that is not a list of the route\'s shape is a 400 before anything is written; none at all is fine', async () => {
        const bad = build();
        await expect(bad.ctrl.getCreate(body({ jUsers: '[{"nUserid":"x"}]' }))).rejects.toBeInstanceOf(BadRequestException);
        await expect(bad.ctrl.getCreate(body({ jUsers: 'not json' }))).rejects.toBeInstanceOf(BadRequestException);
        expect(spCalls(bad.db)).toEqual([]);
        const none = build();
        await none.ctrl.taskBuilder(body({ jUsers: undefined }));
        expect(spCalls(none.db)).toContain('task_insert');
    });

    it('assignableTaskUsers: malformed ids are never assignable and ask nothing; the SQL keeps the owner\'s team rule', async () => {
        const db = { rowQuery: jest.fn() };
        expect(await assignableTaskUsers(db as any, CASE, ME, ['x'])).toEqual(new Set());
        expect(await assignableTaskUsers(db as any, 'x', ME, [MATE])).toEqual(new Set());
        expect(db.rowQuery).not.toHaveBeenCalled();
        expect(TASK_ASSIGNABLE_SQL).toContain(`c."nTeamid" = t."nTeamid"`);
        expect(TASK_ASSIGNABLE_SQL).toContain(`t."cStatus" = 'A'`);
        expect(TASK_ASSIGNABLE_SQL).toContain(`u."isAdmin" = true`);
    });
});
