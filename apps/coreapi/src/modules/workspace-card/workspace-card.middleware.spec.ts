import { WORK, WORK_DENIED } from '@app/global/utility/module-permission/workspace-keys';
import { WORK_REF_CASE_SQL, WORK_TASK_SQL, WorkspaceCardMiddleware, workLookups } from './workspace-card.middleware';

const CASE = '11111111-1111-4111-8111-111111111111';
const OTHER_CASE = '33333333-3333-4333-8333-333333333333';
const USER = '22222222-2222-4222-8222-222222222222';
const TASK = '44444444-4444-4444-8444-444444444444';
const VIEW = '55555555-5555-4555-8555-555555555555';

interface Opts {
    on?: Record<string, string[]>; // case -> keys on
    member?: string[]; // cases where USER is an active member (default: every case)
    refCase?: Record<string, string>; // object id -> case
    task?: Record<string, unknown> | null;
    fail?: 'ref' | 'task' | 'key';
}

function stubDb(o: Opts = {}) {
    const calls: string[] = [];
    return {
        calls,
        rowQuery: jest.fn(async (text: string, params: any[]) => {
            if (text.includes('et_my_case_allows')) {
                calls.push(`key ${params[0]} ${params[2]}`);
                if (o.fail === 'key') return { success: false, error: 'down' };
                return { success: true, data: [{ ok: (o.on?.[params[0]] ?? []).includes(params[2]) }] };
            }
            if (text.includes('unnest($1::uuid[])')) {
                calls.push(`ref ${params[0].join(',')}`);
                if (o.fail === 'ref') return { success: false, error: 'down' };
                const cases = [...new Set((params[0] as string[]).map((i) => o.refCase?.[i]).filter(Boolean))];
                return { success: true, data: cases.map((c) => ({ nCaseid: c })) };
            }
            if (text === WORK_TASK_SQL) {
                calls.push(`task ${params[0]}`);
                if (o.fail === 'task') return { success: false, error: 'down' };
                return { success: true, data: o.task ? [o.task] : [] };
            }
            calls.push(`member ${params[0]}`);
            return { success: true, data: [{ ok: (o.member ?? [CASE, OTHER_CASE]).includes(params[0]) }] };
        }),
        executeRef: jest.fn(async () => ({ success: true, data: [[{ jPermission: [], jEnforced: [] }]] })),
    };
}

function run(db: any, method: string, url: string, src: Record<string, unknown>, isAdmin = false) {
    const req: any = { method, originalUrl: url, isAdmin, body: method === 'GET' ? undefined : src, query: method === 'GET' ? src : {} };
    const res: any = { status: jest.fn(() => res), json: jest.fn(() => res) };
    const next = jest.fn();
    return new WorkspaceCardMiddleware(db).use(req, res, next).then(() => ({ res, next }));
}

describe('WorkspaceCardMiddleware (coreapi)', () => {
    it('lets a route of no card through without a query', async () => {
        const db = stubDb();
        const { next } = await run(db, 'GET', '/workspace/views', { nCaseid: CASE, nMasterid: USER });
        expect(next).toHaveBeenCalled();
        expect(db.rowQuery).not.toHaveBeenCalled();
    });

    it('lets a super admin through without a query', async () => {
        const db = stubDb();
        const { next } = await run(db, 'POST', '/task/taskdelete', { nTaskid: TASK, nMasterid: USER }, true);
        expect(next).toHaveBeenCalled();
        expect(db.rowQuery).not.toHaveBeenCalled();
    });

    it('refuses a member whose key is off: 403 with the key and its sentence, nothing passed on', async () => {
        const db = stubDb({ on: { [CASE]: [WORK.SAVE_VIEWS] } });
        const { res, next } = await run(db, 'POST', '/workspace/views', { nCaseid: CASE, nMasterid: USER, bShared: true, cName: 'x' });
        expect(next).not.toHaveBeenCalled();
        expect(res.status).toHaveBeenCalledWith(403);
        expect(res.json).toHaveBeenCalledWith(expect.objectContaining({ cCode: 'permission_denied', cKey: WORK.SHARE_VIEW, message: WORK_DENIED[WORK.SHARE_VIEW] }));
    });

    it('passes a member whose keys are on', async () => {
        const db = stubDb({ on: { [CASE]: [WORK.SAVE_VIEWS] } });
        const { next } = await run(db, 'POST', '/workspace/views', { nCaseid: CASE, nMasterid: USER, cName: 'x' });
        expect(next).toHaveBeenCalled();
    });

    it('a view delete is checked in the view\'s stored case, not a case the body names', async () => {
        const db = stubDb({ refCase: { [VIEW]: OTHER_CASE }, on: { [CASE]: [WORK.DELETE_VIEWS] } });
        const { res, next } = await run(db, 'DELETE', '/workspace/views', { nWVid: VIEW, nCaseid: CASE, nMasterid: USER });
        expect(next).not.toHaveBeenCalled();
        expect(res.json).toHaveBeenCalledWith(expect.objectContaining({ cKey: WORK.DELETE_VIEWS }));
        expect(db.calls).toContain(`key ${OTHER_CASE} ${WORK.DELETE_VIEWS}`);
        expect(db.calls.some((c) => c.startsWith(`key ${CASE}`))).toBe(false);
    });

    it('a task delete with only nTaskid takes the case from the stored task', async () => {
        const db = stubDb({ refCase: { [TASK]: CASE }, on: { [CASE]: [WORK.DELETE_TASK] } });
        const { next } = await run(db, 'POST', '/task/taskdelete', { nTaskid: TASK, nMasterid: USER });
        expect(next).toHaveBeenCalled();
        expect(db.calls).toContain(`key ${CASE} ${WORK.DELETE_TASK}`);
    });

    it('a task builder edit reads the stored task and asks the keys of what changes', async () => {
        const db = stubDb({
            task: { nCaseid: CASE, jStatuses: [240], jProgress: [50], jAssignees: [] },
            on: { [CASE]: [WORK.EDIT_TASK] },
        });
        const { res, next } = await run(db, 'POST', '/task/taskBuilder/v2', {
            permission: 'E', nTaskid: TASK, nCaseid: CASE, nStatus: 241, nProgress: 50, jUsers: '[]', nMasterid: USER,
        });
        expect(next).not.toHaveBeenCalled();
        expect(res.json).toHaveBeenCalledWith(expect.objectContaining({ cKey: WORK.CHANGE_TASK_STATUS }));
    });

    it('a person with no active team row keeps today\'s rule (passes)', async () => {
        const db = stubDb({ member: [] });
        const { next } = await run(db, 'POST', '/task/taskBuilder/v2', { permission: 'N', nCaseid: CASE, jUsers: '[]', nMasterid: USER });
        expect(next).toHaveBeenCalled();
    });

    it('a request with no case found anywhere is left to the route', async () => {
        const db = stubDb();
        const { next } = await run(db, 'POST', '/task/taskdelete', { nTaskid: TASK, nMasterid: USER });
        expect(next).toHaveBeenCalled();
        expect(db.calls.some((c) => c.startsWith('key'))).toBe(false);
    });

    it('switching back to Essential is not checked (D4)', async () => {
        const db = stubDb();
        const { next } = await run(db, 'POST', '/team-setup/uimode', { nCaseid: CASE, cUIMode: 'E', nMasterid: USER });
        expect(next).toHaveBeenCalled();
        expect(db.rowQuery).not.toHaveBeenCalled();
    });

    it('a stored row that cannot be read refuses (503)', async () => {
        for (const fail of ['ref', 'task', 'key'] as const) {
            const db = stubDb({ fail, refCase: { [TASK]: CASE } });
            const src = fail === 'task'
                ? { permission: 'E', nTaskid: TASK, nCaseid: CASE, jUsers: '[]', nMasterid: USER }
                : { nTaskid: TASK, nMasterid: USER };
            const { res, next } = await run(db, 'POST', fail === 'task' ? '/task/taskBuilder/v2' : '/task/taskdelete', src);
            expect(next).not.toHaveBeenCalled();
            expect(res.status).toHaveBeenCalledWith(503);
        }
    });

    it('an unidentified caller is refused with the route\'s key', async () => {
        const db = stubDb();
        const { res, next } = await run(db, 'POST', '/task/taskdelete', { nTaskid: TASK, nMasterid: 'nobody' });
        expect(next).not.toHaveBeenCalled();
        expect(res.json).toHaveBeenCalledWith(expect.objectContaining({ cKey: WORK.DELETE_TASK }));
    });
});

describe('workLookups.task', () => {
    it('maps the stored task row', async () => {
        const db = stubDb({ task: { nCaseid: CASE.toUpperCase(), jStatuses: [240, null], jProgress: [50], jAssignees: [USER.toUpperCase()] } });
        expect(await workLookups(db as any).task(TASK)).toEqual({ nCaseid: CASE, statuses: [240, null], progress: [50], assignees: [USER] });
    });

    it('null for no task, down for a failed read', async () => {
        expect(await workLookups(stubDb({ task: null }) as any).task(TASK)).toBeNull();
        expect(await workLookups(stubDb({ fail: 'task' }) as any).task(TASK)).toBe('down');
    });
});

describe('WORK_REF_CASE_SQL', () => {
    it('reads the case of a task, a saved view, a fact and a document from the stored row', () => {
        expect(WORK_REF_CASE_SQL.task).toContain('"TaskMaster"');
        expect(WORK_REF_CASE_SQL.view).toContain('"WorkspaceView"');
        expect(WORK_REF_CASE_SQL.fact).toContain('"FactMaster"');
        expect(WORK_REF_CASE_SQL.document).toContain('"BundleDetail"');
    });
});
