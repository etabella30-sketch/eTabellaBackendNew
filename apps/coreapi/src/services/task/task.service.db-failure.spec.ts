import { Logger } from '@nestjs/common';
import { TaskService } from './task.service';
import { TASK_ACCESS_SQL } from './task-access';
import { dbWordsIn, pgError } from '../db-failure-reply.testing';

const ME = '11111111-1111-4111-8111-111111111111';
const CASE = '44444444-4444-4444-8444-444444444444';
const TASK = '99999999-9999-4999-8999-999999999999';
const FACT = '55555555-5555-4555-8555-555555555555';

/** Every task procedure fails with a pg error; the access checks pass (the caller is a platform admin, the fact is theirs). */
function build(failure: () => any = () => ({ success: false, error: pgError() })) {
    const db = {
        executeRef: jest.fn(async (name: string) => {
            if (name === 'fact_permissions') return { success: true, data: [[{ nFSid: FACT, nUserid: ME, bCanView: true, bCanEdit: true }]] };
            return failure();
        }),
        rowQuery: jest.fn(async (sql: string) => {
            if (sql === TASK_ACCESS_SQL) {
                return { success: true, data: [{ bAdmin: true, bMember: true, bCreator: true, bAssignee: false, jAssignees: [], nCaseid: CASE }] };
            }
            return { success: true, data: [] };
        }),
    };
    const svc = new TaskService(db as any, { sendNotification: jest.fn() } as any);
    return { svc, db };
}

const body = () => ({ nMasterid: ME, nTaskid: TASK, nCaseid: CASE, nFSid: FACT, permission: 'E', nProgress: 50 }) as any;

/** Every task-service step that answers a failed procedure itself. */
const STEPS: Array<[string, (svc: TaskService) => Promise<unknown>]> = [
    ['taskCreate', (s) => s.taskCreate(body())],
    ['taskCreateV2', (s) => s.taskCreateV2(body())],
    ['createTaskDetail', (s) => s.createTaskDetail(body())],
    ['createTaskDetailV2', (s) => s.createTaskDetailV2(body())],
    ['createTaskReminder', (s) => s.createTaskReminder(body())],
    ['createTaskReminderV2', (s) => s.createTaskReminderV2(body())],
    ['createTaskAssign', (s) => s.createTaskAssign(body())],
    ['updateTask', (s) => s.updateTask(body())],
    ['taskDelete', (s) => s.taskDelete(body())],
    ['getTasklist', (s) => s.getTasklist({ nMasterid: ME, nCaseid: CASE } as any)],
    ['getTaskDetail', (s) => s.getTaskDetail({ nMasterid: ME, nTaskid: TASK } as any)],
    ['getTaskDetailV2', (s) => s.getTaskDetailV2({ nMasterid: ME, nTaskid: TASK } as any)],
    ['facttaskdelete', (s) => s.facttaskdelete(body())],
    ['updateTaskProgress', (s) => s.updateTaskProgress(body())],
    ['updateTaskStatus', (s) => s.updateTaskStatus(body())],
];

describe('coreapi task routes: a failed procedure answers without the database\'s words (Workspace card W4)', () => {
    let logged: jest.SpyInstance;
    beforeEach(() => { logged = jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined); });
    afterEach(() => jest.restoreAllMocks());

    it.each(STEPS)('%s: { msg -1, value } only, and the failure is logged', async (_name, run) => {
        const { svc } = build();
        const reply = await run(svc);
        const row: any = Array.isArray(reply) ? reply[0] : reply;
        expect(row).toEqual({ msg: -1, value: expect.any(String) });
        expect(dbWordsIn(reply)).toEqual([]);
        expect(logged).toHaveBeenCalled();
        expect(String(logged.mock.calls.at(-1)?.[0])).toContain('23503');
    });

    it('a Case mode refusal (an @app/permissions rule, before the procedure) still tells its own words', async () => {
        const refusal = { success: false, error: 'Advanced records are view-only in Essential for this case. Switch to Advanced to modify them.', code: 'forbidden' };
        const { svc } = build(() => refusal);
        expect(await svc.taskCreateV2(body())).toEqual({ msg: -1, value: 'Failed ', error: refusal.error });
        expect(await svc.updateTaskStatus(body())).toEqual([{ msg: -1, value: 'Failed ', error: refusal.error }]);
    });
});
