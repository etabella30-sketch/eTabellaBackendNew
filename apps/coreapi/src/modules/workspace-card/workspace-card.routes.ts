import { isUuidText } from '@app/api-kernel';
import { matchReaderRoute } from '@app/global/utility/module-permission/reader-card-plans';
import { WORK, WorkKey } from '@app/global/utility/module-permission/workspace-keys';
import { requestedAssigneeIds, sameAssignees } from '../../services/task/task-access';

/**
 * Workspace card (front-end plan 2026-12-13-workspace-card, owner D1 (a)): the coreapi routes of the card and the keys
 * each asks. The writes ask the key of what the body changes; the task reads ask View tasks (TS, switch rule, D3 a).
 * A route naming only an object (nTaskid, nWVid, nFSid, a document) takes the case from the stored row, never from the
 * body; a route naming both is checked in both cases. The legacy task routes ask the same keys as their new twins.
 */

/** Objects whose case the middleware reads from the stored row. */
export type WorkRefKind = 'task' | 'view' | 'fact' | 'document';

export interface WorkPlan {
    readonly cases: readonly string[];
    readonly refs: readonly { kind: WorkRefKind; ids: readonly string[] }[];
    readonly keys: readonly WorkKey[];
}

/** A stored task, for the task builder's edit: its case, the status and progress of its detail rows, its assignees. */
export interface StoredTask {
    nCaseid: string | null;
    statuses: (number | null)[];
    progress: (number | null)[];
    assignees: string[];
}

export interface WorkLookups {
    task(nTaskid: string): Promise<StoredTask | null | 'down'>;
}

/** 'none' = not this card's concern (let it through); 'down' = a stored row could not be read (503). */
export type WorkPlanResult = WorkPlan | 'none' | 'down';

export interface WorkRoute {
    readonly method: 'GET' | 'POST' | 'PUT' | 'DELETE';
    /** Controller path and handler path, as Nest routes them (matched case-blind at the end of the URL path). */
    readonly path: string;
    /** The key the route is about (the refusal names it when the caller is not identified). */
    readonly base: WorkKey;
    readonly plan: (src: Record<string, unknown>, lookups: WorkLookups, user: string) => Promise<WorkPlanResult>;
}

const id = (v: unknown): string | null => (isUuidText(v) ? (v as string).toLowerCase() : null);
const ids = (...values: unknown[]): string[] => values.map(id).filter((v): v is string => v !== null);

/** A JSON array string (or an array) of ids, lower case; anything else gives none. */
export function idList(value: unknown): string[] {
    let parsed: unknown = value;
    if (typeof value === 'string') {
        try { parsed = JSON.parse(value); } catch { return []; }
    }
    return Array.isArray(parsed) ? ids(...parsed) : [];
}

const plan = (keys: WorkKey[], cases: unknown[] = [], refs: { kind: WorkRefKind; ids: string[] }[] = []): WorkPlan =>
    ({ keys, cases: ids(...cases), refs: refs.filter((r) => r.ids.length) });

/** A route that names its case and asks `keys`. */
const inCase = (keys: WorkKey[]) => async (s: Record<string, unknown>) => plan(keys, [s['nCaseid']]);
/** A route that names a task (and maybe other objects) and asks `keys` in their cases. */
const onTask = (keys: WorkKey[], more: (s: Record<string, unknown>) => { kind: WorkRefKind; ids: string[] }[] = () => []) =>
    async (s: Record<string, unknown>) => plan(keys, [], [{ kind: 'task', ids: ids(s['nTaskid']) }, ...more(s)]);

const isTrue = (v: unknown) => v === true || v === 'true' || v === 1 || v === '1';
const num = (v: unknown): number | null => (v === null || v === undefined || v === '' || !Number.isFinite(Number(v)) ? null : Number(v));

/** Does the body's status or progress differ from a stored detail row? (A missing progress counts as 0.) */
export function statusChanges(src: Record<string, unknown>, task: StoredTask): boolean {
    const status = num(src['nStatus']);
    const progress = num(src['nProgress']);
    if (status !== null && task.statuses.some((s) => s !== status)) return true;
    if (progress !== null && task.progress.some((p) => (p ?? 0) !== progress)) return true;
    return false;
}

/**
 * task/taskBuilder (v1: jUsers = ids) and taskBuilder/v2 (jUsers = objects). permission 'N' creates: Create task, and
 * Assign users when it names anyone but the caller. Any other permission edits the stored task (the route's own rule):
 * Edit task; Assign users when the assignee list differs from the stored one; Change task status when the status or
 * progress differs from the stored one.
 */
const taskBuilder = (format: 'ids' | 'objects') => async (s: Record<string, unknown>, lookups: WorkLookups, user: string): Promise<WorkPlanResult> => {
    const asked = requestedAssigneeIds(s['jUsers'], format);
    if (s['permission'] === 'N') {
        const others = (asked ?? []).filter((u) => u !== user);
        return plan(others.length ? [WORK.CREATE_TASK, WORK.ASSIGN_TASK] : [WORK.CREATE_TASK], [s['nCaseid']]);
    }
    const nTaskid = id(s['nTaskid']);
    if (!nTaskid) return plan([WORK.EDIT_TASK], [s['nCaseid']]);
    const task = await lookups.task(nTaskid);
    if (task === 'down') return 'down';
    const keys: WorkKey[] = [WORK.EDIT_TASK];
    if (task && asked && !sameAssignees(asked, task.assignees)) keys.push(WORK.ASSIGN_TASK);
    if (task && statusChanges(s, task)) keys.push(WORK.CHANGE_TASK_STATUS);
    return plan(keys, [s['nCaseid'], task?.nCaseid]);
};

const T = WORK;
export const WORKSPACE_CORE_ROUTES: readonly WorkRoute[] = Object.freeze([
    // Saved views and templates (WorkspaceController).
    {
        method: 'POST', path: 'workspace/views', base: T.SAVE_VIEWS,
        plan: async (s) => plan(isTrue(s['bShared']) ? [T.SAVE_VIEWS, T.SHARE_VIEW] : [T.SAVE_VIEWS], [s['nCaseid']], [{ kind: 'view', ids: ids(s['nWVid']) }]),
    },
    { method: 'DELETE', path: 'workspace/views', base: T.DELETE_VIEWS, plan: async (s) => plan([T.DELETE_VIEWS], [], [{ kind: 'view', ids: ids(s['nWVid']) }]) },
    // Advanced mode: switching to Advanced needs the key, back to Essential never (D4).
    {
        method: 'POST', path: 'team-setup/uimode', base: T.ADVANCED,
        plan: async (s) => (s['cUIMode'] === 'A' ? plan([T.ADVANCED], [s['nCaseid']]) : 'none'),
    },
    // Task writes (TaskController, the Workspace task link, AssignController, the legacy side navigation).
    { method: 'POST', path: 'task/taskBuilder', base: T.CREATE_TASK, plan: taskBuilder('ids') },
    { method: 'POST', path: 'task/taskBuilder/v2', base: T.CREATE_TASK, plan: taskBuilder('objects') },
    {
        method: 'POST', path: 'task/updateTask', base: T.EDIT_TASK,
        plan: async (s) => onTask([s['permission'] === 'S' ? T.CHANGE_TASK_STATUS : T.EDIT_TASK])(s),
    },
    { method: 'POST', path: 'task/updateTaskProgress', base: T.CHANGE_TASK_STATUS, plan: onTask([T.CHANGE_TASK_STATUS]) },
    { method: 'POST', path: 'task/taskBuilder/updatestatus', base: T.CHANGE_TASK_STATUS, plan: onTask([T.CHANGE_TASK_STATUS]) },
    { method: 'POST', path: 'sidenav/task/status/update', base: T.CHANGE_TASK_STATUS, plan: onTask([T.CHANGE_TASK_STATUS]) },
    { method: 'POST', path: 'task/taskdelete', base: T.DELETE_TASK, plan: onTask([T.DELETE_TASK]) },
    {
        method: 'POST', path: 'workspace/tasks/factlink', base: T.LINK_TASK,
        plan: onTask([T.LINK_TASK], (s) => [{ kind: 'fact', ids: idList(s['jFactids']) }]),
    },
    { method: 'POST', path: 'task/facttaskdelete', base: T.LINK_TASK, plan: onTask([T.LINK_TASK], (s) => [{ kind: 'fact', ids: ids(s['nFSid']) }]) },
    { method: 'POST', path: 'assign/assigntask', base: T.LINK_TASK, plan: onTask([T.LINK_TASK]) },
    { method: 'POST', path: 'assign/unassigntask', base: T.LINK_TASK, plan: onTask([T.LINK_TASK]) },
    // Task reads: View tasks (TS, switch rule).
    { method: 'GET', path: 'workspace/tasks/list', base: T.VIEW_TASKS, plan: inCase([T.VIEW_TASKS]) },
    { method: 'GET', path: 'workspace/tasks/users', base: T.VIEW_TASKS, plan: inCase([T.VIEW_TASKS]) },
    { method: 'GET', path: 'task/gettask', base: T.VIEW_TASKS, plan: inCase([T.VIEW_TASKS]) },
    { method: 'GET', path: 'task/gettaskdetail', base: T.VIEW_TASKS, plan: onTask([T.VIEW_TASKS]) },
    { method: 'GET', path: 'task/gettaskdetail/v2', base: T.VIEW_TASKS, plan: onTask([T.VIEW_TASKS]) },
    { method: 'GET', path: 'sidenav/file/tasks', base: T.VIEW_TASKS, plan: inCase([T.VIEW_TASKS]) },
    { method: 'GET', path: 'sidenav/tasksbyissue', base: T.VIEW_TASKS, plan: inCase([T.VIEW_TASKS]) },
    { method: 'GET', path: 'sidenav/filetask/files', base: T.VIEW_TASKS, plan: onTask([T.VIEW_TASKS]) },
    {
        method: 'GET', path: 'navigation/facttasks', base: T.VIEW_TASKS,
        plan: async (s) => plan([T.VIEW_TASKS], [], [{ kind: 'document', ids: ids(s['nBundledetailid']) }]),
    },
    {
        method: 'GET', path: 'navigation/filetasks', base: T.VIEW_TASKS,
        plan: async (s) => plan([T.VIEW_TASKS], [], [{ kind: 'document', ids: ids(s['nBundledetailid']) }]),
    },
    { method: 'GET', path: 'fact/facttask', base: T.VIEW_TASKS, plan: async (s) => plan([T.VIEW_TASKS], [], [{ kind: 'fact', ids: ids(s['nFSid']) }]) },
    { method: 'GET', path: 'assign/viewTask', base: T.VIEW_TASKS, plan: async (s) => plan([T.VIEW_TASKS], [], [{ kind: 'document', ids: idList(s['jBDids']) }]) },
] as WorkRoute[]);

/** The card route of a coreapi request, or undefined. */
export const workspaceCoreRouteOf = (method: string, url: string): WorkRoute | undefined =>
    matchReaderRoute(WORKSPACE_CORE_ROUTES, method, url);
