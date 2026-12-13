import {
    CardKeyDb, CardKeyRefusal, CardKeyRules, cardKeyRefused, cardKeyRefusal, cardMemberKeyRefusal,
} from './card-key-check';

/**
 * Workspace card (plan docs/superpowers/plans/2026-12-13-workspace-card.md in the front-end repo, owner D1-D6 (a)):
 * the 16 keys, the refusal sentences (the front end's core/auth/workspace-card.ts, word for word) and the check the
 * coreapi and realtime-server routes ask before a Workspace write or a task read (the shared card-key-check.ts).
 *
 *  - D3 (a): Open Workspace (WS) and View tasks (TS) follow only their old code's switch rule.
 *  - The task writes the front end puts behind TS today also need TS by that rule, on top of their own key.
 *  - D1 (a): Open Workspace and the four case preparation keys have no route of their own: screen-only.
 */
export const WORK = Object.freeze({
    OPEN: 'work.open_workspace',
    ADVANCED: 'work.use_advanced_mode',
    SAVE_VIEWS: 'work.save_views_and_templates',
    SHARE_VIEW: 'work.share_a_view_with_the_case_team',
    DELETE_VIEWS: 'work.delete_views',
    VIEW_TASKS: 'work.view_tasks',
    CREATE_TASK: 'work.create_task',
    EDIT_TASK: 'work.edit_task',
    ASSIGN_TASK: 'work.assign_users_to_a_task',
    CHANGE_TASK_STATUS: 'work.change_task_status',
    LINK_TASK: 'work.link_task_to_fact_or_documents',
    DELETE_TASK: 'work.delete_task',
    CASE_PREP: 'work.use_case_prep',
    RT_SIMULATION: 'work.run_rt_simulation',
    CASE_TIMELINE: 'work.view_case_timeline',
    WITNESS_VIEW: 'work.open_witness_view',
} as const);
export type WorkKey = (typeof WORK)[keyof typeof WORK];

const W = WORK;
const no = (what: string) => `You do not have permission to ${what} in this case.`;

/** The refusal sentence of each key; the front end adds who can give access. */
export const WORK_DENIED: Readonly<Record<WorkKey, string>> = Object.freeze({
    [W.OPEN]: no('open the Workspace'),
    [W.ADVANCED]: no('use Advanced mode'),
    [W.SAVE_VIEWS]: no('save views and templates'),
    [W.SHARE_VIEW]: no('share views with the case team'),
    [W.DELETE_VIEWS]: no('delete views'),
    [W.VIEW_TASKS]: no('view tasks'),
    [W.CREATE_TASK]: no('create tasks'),
    [W.EDIT_TASK]: no('edit tasks'),
    [W.ASSIGN_TASK]: no('assign people to tasks'),
    [W.CHANGE_TASK_STATUS]: no('change task status'),
    [W.LINK_TASK]: no('link tasks to facts or documents'),
    [W.DELETE_TASK]: no('delete tasks'),
    [W.CASE_PREP]: no('use Case prep'),
    [W.RT_SIMULATION]: no('run the RT Simulation'),
    [W.CASE_TIMELINE]: no('view the case timeline'),
    [W.WITNESS_VIEW]: no('open the witness view'),
});

/** The task writes that also need TS (Tasks) by its switch rule. */
export const WORK_TS_KEYS: ReadonlySet<string> = new Set<string>([
    W.CREATE_TASK, W.EDIT_TASK, W.ASSIGN_TASK, W.CHANGE_TASK_STATUS, W.LINK_TASK, W.DELETE_TASK,
]);

/** The Workspace card's rules for the shared check. */
export const WORK_RULES: CardKeyRules = Object.freeze({
    denied: WORK_DENIED,
    oldCodeOf: Object.freeze({ [W.OPEN]: 'WS', [W.VIEW_TASKS]: 'TS' }),
    alsoNeeds: (key: string) => (WORK_TS_KEYS.has(key) ? 'TS' : undefined),
});

export const workKeyRefused = (key: string): CardKeyRefusal => cardKeyRefused(WORK_RULES, key);

/** null when every key is allowed for the person in the case; else the refusal (403 with the key, or 503). */
export function workKeyRefusal(db: CardKeyDb, nCaseid: unknown, nUserid: unknown, keys: readonly string[]): Promise<CardKeyRefusal | null> {
    return cardKeyRefusal(db, WORK_RULES, nCaseid, nUserid, keys);
}

/** workKeyRefusal for a member of the case; a person with no active team row keeps today's rule (null). */
export function workMemberKeyRefusal(db: CardKeyDb, nCaseid: unknown, nUserid: unknown, keys: readonly string[]): Promise<CardKeyRefusal | null> {
    return cardMemberKeyRefusal(db, WORK_RULES, nCaseid, nUserid, keys);
}
