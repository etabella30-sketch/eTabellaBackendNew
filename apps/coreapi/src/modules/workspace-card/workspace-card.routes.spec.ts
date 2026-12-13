import { WORK } from '@app/global/utility/module-permission/workspace-keys';
import { StoredTask, WORKSPACE_CORE_ROUTES, WorkLookups, idList, statusChanges, workspaceCoreRouteOf } from './workspace-card.routes';

const CASE = '11111111-1111-4111-8111-111111111111';
const OTHER_CASE = '33333333-3333-4333-8333-333333333333';
const USER = '22222222-2222-4222-8222-222222222222';
const TASK = '44444444-4444-4444-8444-444444444444';
const VIEW = '55555555-5555-4555-8555-555555555555';
const FACT = '66666666-6666-4666-8666-666666666666';
const DOC = '77777777-7777-4777-8777-777777777777';
const PAT = '88888888-8888-4888-8888-888888888888';

const stored = (over: Partial<StoredTask> = {}): StoredTask =>
    ({ nCaseid: CASE, statuses: [240], progress: [50], assignees: [PAT], ...over });
const lookups = (task: StoredTask | null | 'down' = stored()): WorkLookups & { task: jest.Mock } =>
    ({ task: jest.fn(async () => task) });

async function planOf(method: string, path: string, src: Record<string, unknown>, l: WorkLookups = lookups()) {
    const route = workspaceCoreRouteOf(method, '/coreapi/' + path);
    if (!route) throw new Error(`no route ${method} ${path}`);
    return route.plan(src, l, USER);
}

describe('Workspace card coreapi routes', () => {
    it('matches by method and the end of the path, case-blind, query ignored', () => {
        expect(workspaceCoreRouteOf('POST', '/api/task/taskbuilder/v2?x=1')?.path).toBe('task/taskBuilder/v2');
        expect(workspaceCoreRouteOf('POST', '/task/taskBuilder')?.path).toBe('task/taskBuilder');
        expect(workspaceCoreRouteOf('GET', '/workspace/views')).toBeUndefined();
        expect(workspaceCoreRouteOf('POST', '/workspace/private-groups')).toBeUndefined();
    });

    it('names every route once', () => {
        const names = WORKSPACE_CORE_ROUTES.map((r) => `${r.method} ${r.path.toLowerCase()}`);
        expect(new Set(names).size).toBe(names.length);
    });

    describe('saved views', () => {
        it('save asks Save views; a shared save also Share a view; a named view adds its stored case', async () => {
            expect(await planOf('POST', 'workspace/views', { nCaseid: CASE })).toEqual({ keys: [WORK.SAVE_VIEWS], cases: [CASE], refs: [] });
            expect(await planOf('POST', 'workspace/views', { nCaseid: CASE, bShared: true, nWVid: VIEW })).toEqual({
                keys: [WORK.SAVE_VIEWS, WORK.SHARE_VIEW], cases: [CASE], refs: [{ kind: 'view', ids: [VIEW] }],
            });
            expect((await planOf('POST', 'workspace/views', { nCaseid: CASE, bShared: 'false' }) as any).keys).toEqual([WORK.SAVE_VIEWS]);
        });

        it('delete asks Delete views in the view\'s stored case (the body names no case)', async () => {
            expect(await planOf('DELETE', 'workspace/views', { nWVid: VIEW, nCaseid: OTHER_CASE })).toEqual({
                keys: [WORK.DELETE_VIEWS], cases: [], refs: [{ kind: 'view', ids: [VIEW] }],
            });
        });
    });

    it('Advanced mode: switching to Advanced asks the key, back to Essential nothing (D4)', async () => {
        expect(await planOf('POST', 'team-setup/uimode', { nCaseid: CASE, cUIMode: 'A' })).toEqual({ keys: [WORK.ADVANCED], cases: [CASE], refs: [] });
        expect(await planOf('POST', 'team-setup/uimode', { nCaseid: CASE, cUIMode: 'E' })).toBe('none');
    });

    describe('task builder', () => {
        it('create asks Create task; naming someone else also Assign users; naming only the caller does not', async () => {
            const v2 = (jUsers: unknown[]) => planOf('POST', 'task/taskBuilder/v2', { permission: 'N', nCaseid: CASE, jUsers: JSON.stringify(jUsers) });
            expect(await v2([])).toEqual({ keys: [WORK.CREATE_TASK], cases: [CASE], refs: [] });
            expect((await v2([{ nUserid: USER }]) as any).keys).toEqual([WORK.CREATE_TASK]);
            expect((await v2([{ nUserid: PAT }]) as any).keys).toEqual([WORK.CREATE_TASK, WORK.ASSIGN_TASK]);
            const v1 = await planOf('POST', 'task/taskBuilder', { permission: 'N', nCaseid: CASE, jUsers: JSON.stringify([PAT]) });
            expect((v1 as any).keys).toEqual([WORK.CREATE_TASK, WORK.ASSIGN_TASK]);
        });

        it('an edit that changes only the fields asks Edit task, in the stored task\'s case and the named case', async () => {
            const l = lookups(stored({ nCaseid: OTHER_CASE }));
            const p = await planOf('POST', 'task/taskBuilder/v2', {
                permission: 'E', nTaskid: TASK, nCaseid: CASE, nStatus: 240, nProgress: 50, jUsers: JSON.stringify([{ nUserid: PAT }]),
            }, l);
            expect(p).toEqual({ keys: [WORK.EDIT_TASK], cases: [CASE, OTHER_CASE], refs: [] });
            expect(l.task).toHaveBeenCalledWith(TASK);
        });

        it('a status-only change also asks Change task status (Review Focus 1)', async () => {
            const p = await planOf('POST', 'task/taskBuilder/v2', {
                permission: 'E', nTaskid: TASK, nCaseid: CASE, nStatus: 241, nProgress: 50, jUsers: JSON.stringify([{ nUserid: PAT }]),
            });
            expect((p as any).keys).toEqual([WORK.EDIT_TASK, WORK.CHANGE_TASK_STATUS]);
        });

        it('a changed assignee list also asks Assign users', async () => {
            const p = await planOf('POST', 'task/taskBuilder/v2', {
                permission: 'E', nTaskid: TASK, nCaseid: CASE, nStatus: 240, nProgress: 50, jUsers: JSON.stringify([{ nUserid: USER }]),
            });
            expect((p as any).keys).toEqual([WORK.EDIT_TASK, WORK.ASSIGN_TASK]);
        });

        it('a task that cannot be read is 503; an unknown task asks Edit task in the named case', async () => {
            expect(await planOf('POST', 'task/taskBuilder/v2', { permission: 'E', nTaskid: TASK, nCaseid: CASE }, lookups('down'))).toBe('down');
            expect(await planOf('POST', 'task/taskBuilder/v2', { permission: 'E', nTaskid: TASK, nCaseid: CASE }, lookups(null))).toEqual({
                keys: [WORK.EDIT_TASK], cases: [CASE], refs: [],
            });
        });
    });

    it('task writes that name only a task take the stored task\'s case (Review Focus 2)', async () => {
        const refs = [{ kind: 'task', ids: [TASK] }];
        expect(await planOf('POST', 'task/taskdelete', { nTaskid: TASK, nCaseid: OTHER_CASE })).toEqual({ keys: [WORK.DELETE_TASK], cases: [], refs });
        expect(await planOf('POST', 'task/taskBuilder/updatestatus', { nTaskid: TASK })).toEqual({ keys: [WORK.CHANGE_TASK_STATUS], cases: [], refs });
        expect(await planOf('POST', 'task/updateTaskProgress', { nTaskid: TASK })).toEqual({ keys: [WORK.CHANGE_TASK_STATUS], cases: [], refs });
        expect(await planOf('POST', 'sidenav/task/status/update', { nTaskid: TASK })).toEqual({ keys: [WORK.CHANGE_TASK_STATUS], cases: [], refs });
        expect((await planOf('POST', 'task/updateTask', { nTaskid: TASK, permission: 'S' }) as any).keys).toEqual([WORK.CHANGE_TASK_STATUS]);
        expect((await planOf('POST', 'task/updateTask', { nTaskid: TASK, permission: 'E' }) as any).keys).toEqual([WORK.EDIT_TASK]);
        expect(await planOf('POST', 'assign/assigntask', { nTaskid: TASK })).toEqual({ keys: [WORK.LINK_TASK], cases: [], refs });
        expect(await planOf('POST', 'assign/unassigntask', { nTaskid: TASK })).toEqual({ keys: [WORK.LINK_TASK], cases: [], refs });
    });

    it('linking facts asks Link task in the task\'s case and every fact\'s case', async () => {
        expect(await planOf('POST', 'workspace/tasks/factlink', { nTaskid: TASK, jFactids: JSON.stringify([FACT, 'x']) })).toEqual({
            keys: [WORK.LINK_TASK], cases: [], refs: [{ kind: 'task', ids: [TASK] }, { kind: 'fact', ids: [FACT] }],
        });
        expect(await planOf('POST', 'task/facttaskdelete', { nTaskid: TASK, nFSid: FACT })).toEqual({
            keys: [WORK.LINK_TASK], cases: [], refs: [{ kind: 'task', ids: [TASK] }, { kind: 'fact', ids: [FACT] }],
        });
    });

    it('task reads ask View tasks in the case they name or reach', async () => {
        for (const path of ['workspace/tasks/list', 'workspace/tasks/users', 'task/gettask', 'sidenav/file/tasks', 'sidenav/tasksbyissue']) {
            expect(await planOf('GET', path, { nCaseid: CASE })).toEqual({ keys: [WORK.VIEW_TASKS], cases: [CASE], refs: [] });
        }
        for (const path of ['task/gettaskdetail', 'task/gettaskdetail/v2', 'sidenav/filetask/files']) {
            expect(await planOf('GET', path, { nTaskid: TASK })).toEqual({ keys: [WORK.VIEW_TASKS], cases: [], refs: [{ kind: 'task', ids: [TASK] }] });
        }
        expect(await planOf('GET', 'navigation/facttasks', { nBundledetailid: DOC })).toEqual({ keys: [WORK.VIEW_TASKS], cases: [], refs: [{ kind: 'document', ids: [DOC] }] });
        expect(await planOf('GET', 'fact/facttask', { nFSid: FACT })).toEqual({ keys: [WORK.VIEW_TASKS], cases: [], refs: [{ kind: 'fact', ids: [FACT] }] });
        expect(await planOf('GET', 'assign/viewTask', { jBDids: JSON.stringify([DOC]) })).toEqual({ keys: [WORK.VIEW_TASKS], cases: [], refs: [{ kind: 'document', ids: [DOC] }] });
    });
});

describe('statusChanges', () => {
    it('compares status and progress with every stored detail row; a missing progress counts as 0', () => {
        expect(statusChanges({ nStatus: 240, nProgress: 50 }, stored())).toBe(false);
        expect(statusChanges({ nStatus: 240, nProgress: 60 }, stored())).toBe(true);
        expect(statusChanges({ nProgress: 0 }, stored({ progress: [null] }))).toBe(false);
        expect(statusChanges({ nStatus: 240 }, stored({ statuses: [240, 241] }))).toBe(true);
        expect(statusChanges({}, stored())).toBe(false);
    });
});

describe('idList', () => {
    it('reads a JSON array string or an array of ids; anything else gives none', () => {
        expect(idList(JSON.stringify([FACT, 'x', DOC.toUpperCase()]))).toEqual([FACT, DOC]);
        expect(idList([FACT])).toEqual([FACT]);
        expect(idList('not json')).toEqual([]);
        expect(idList(JSON.stringify({ a: FACT }))).toEqual([]);
    });
});
