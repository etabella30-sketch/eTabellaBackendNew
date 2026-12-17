import {
    WORK, WORK_DENIED, WORK_TS_KEYS, workKeyRefusal, workMemberKeyRefusal,
} from './workspace-keys';
import { readerKeyRefusal, READER } from './reader-keys';

/**
 * Workspace card (front-end plan 2026-12-13-workspace-card, owner D1-D4 (a)): the 16 keys, their sentences and the
 * check the coreapi and realtime-server routes ask before a Workspace write or a task read.
 */

const CASE = '11111111-1111-4111-8111-111111111111';
const USER = '22222222-2222-4222-8222-222222222222';

/** A database stub: `on` = the keys et_my_case_allows says yes to; `denied` / `enforced` = the old-code row (code lists). */
function db(opts: { on?: string[]; denied?: string[]; enforced?: string[]; member?: boolean; failKey?: boolean; failModule?: boolean; failMember?: boolean } = {}) {
    const calls: { kind: string; params: unknown[] }[] = [];
    const jPermission = opts.denied ?? [];
    return {
        calls,
        rowQuery: jest.fn(async (text: string, params: unknown[]) => {
            if (text.includes('et_my_case_allows')) {
                calls.push({ kind: 'key', params });
                if (opts.failKey) return { success: false, error: 'down' };
                return { success: true, data: [{ ok: (opts.on ?? []).includes(String(params[2])) }] };
            }
            calls.push({ kind: 'member', params });
            if (opts.failMember) return { success: false, error: 'down' };
            return { success: true, data: [{ ok: opts.member !== false }] };
        }),
        executeRef: jest.fn(async () => {
            calls.push({ kind: 'module', params: [] });
            if (opts.failModule) return { success: false, error: 'down' };
            return { success: true, data: [[{ jPermission, jEnforced: opts.enforced ?? [] }]] };
        }),
    };
}

describe('workspace-keys constants', () => {
    it('names the 16 Workspace keys once each', () => {
        const keys = Object.values(WORK);
        expect(keys).toHaveLength(16);
        expect(new Set(keys).size).toBe(16);
        for (const k of keys) expect(k.startsWith('work.')).toBe(true);
    });

    it('has the front end\'s sentence for every key, word for word', () => {
        expect(Object.keys(WORK_DENIED).sort()).toEqual(Object.values(WORK).sort());
        expect(WORK_DENIED[WORK.DELETE_TASK]).toBe('You do not have permission to delete tasks in this case.');
        expect(WORK_DENIED[WORK.SHARE_VIEW]).toBe('You do not have permission to share views with the case team in this case.');
        expect(WORK_DENIED[WORK.ADVANCED]).toBe('You do not have permission to use Advanced mode in this case.');
        expect(WORK_DENIED[WORK.VIEW_TASKS]).toBe('You do not have permission to view tasks in this case.');
    });

    it('TS (Tasks) also covers every task write, and only those', () => {
        expect([...WORK_TS_KEYS].sort()).toEqual([
            WORK.ASSIGN_TASK, WORK.CHANGE_TASK_STATUS, WORK.CREATE_TASK, WORK.DELETE_TASK, WORK.EDIT_TASK, WORK.LINK_TASK,
        ].sort());
    });
});

describe('workKeyRefusal', () => {
    it('null when every key is on', async () => {
        const d = db({ on: [WORK.SAVE_VIEWS, WORK.SHARE_VIEW] });
        expect(await workKeyRefusal(d as any, CASE, USER, [WORK.SAVE_VIEWS, WORK.SHARE_VIEW])).toBeNull();
    });

    it('403 with the key and its sentence for the first key that is off', async () => {
        const d = db({ on: [WORK.SAVE_VIEWS] });
        const r = await workKeyRefusal(d as any, CASE, USER, [WORK.SAVE_VIEWS, WORK.SHARE_VIEW]);
        expect(r).toEqual({
            status: 403,
            body: { msg: -1, value: WORK_DENIED[WORK.SHARE_VIEW], message: WORK_DENIED[WORK.SHARE_VIEW], cCode: 'permission_denied', cKey: WORK.SHARE_VIEW },
        });
    });

    it('a task write also needs TS by the switch rule: denied AND switched on refuses, denied alone does not', async () => {
        const off = await workKeyRefusal(db({ on: [WORK.DELETE_TASK], denied: ['TS'], enforced: ['TS'] }) as any, CASE, USER, [WORK.DELETE_TASK]);
        expect(off?.status).toBe(403);
        expect((off?.body as any).cKey).toBe(WORK.DELETE_TASK);
        expect(await workKeyRefusal(db({ on: [WORK.DELETE_TASK], denied: ['TS'] }) as any, CASE, USER, [WORK.DELETE_TASK])).toBeNull();
    });

    it('a view write does not ask TS', async () => {
        const d = db({ on: [WORK.SAVE_VIEWS], denied: ['TS'], enforced: ['TS'] });
        expect(await workKeyRefusal(d as any, CASE, USER, [WORK.SAVE_VIEWS])).toBeNull();
        expect(d.executeRef).not.toHaveBeenCalled();
    });

    it('the old-code keys follow only the switch rule (D3 a): Open Workspace = WS, View tasks = TS', async () => {
        for (const [key, code] of [[WORK.OPEN, 'WS'], [WORK.VIEW_TASKS, 'TS']] as const) {
            const blocked = await workKeyRefusal(db({ denied: [code], enforced: [code] }) as any, CASE, USER, [key]);
            expect((blocked?.body as any).cKey).toBe(key);
            const d = db({ denied: [code] });
            expect(await workKeyRefusal(d as any, CASE, USER, [key])).toBeNull();
            expect(d.calls.some((c) => c.kind === 'key')).toBe(false);
        }
    });

    it('503 "Try again" when a check cannot be read (fails closed)', async () => {
        expect((await workKeyRefusal(db({ failKey: true }) as any, CASE, USER, [WORK.SAVE_VIEWS]))?.status).toBe(503);
        expect((await workKeyRefusal(db({ on: [WORK.EDIT_TASK], failModule: true }) as any, CASE, USER, [WORK.EDIT_TASK]))?.status).toBe(503);
        expect((await workKeyRefusal(db({ failModule: true }) as any, CASE, USER, [WORK.VIEW_TASKS]))?.status).toBe(503);
    });

    it('a malformed case or user refuses the first key without a query', async () => {
        const d = db();
        expect(((await workKeyRefusal(d as any, 'x', USER, [WORK.EDIT_TASK]))?.body as any).cKey).toBe(WORK.EDIT_TASK);
        expect(d.rowQuery).not.toHaveBeenCalled();
    });
});

describe('workMemberKeyRefusal (session assignees keep today\'s rule)', () => {
    it('an active member is checked', async () => {
        expect((await workMemberKeyRefusal(db({ member: true }) as any, CASE, USER, [WORK.CREATE_TASK]))?.status).toBe(403);
    });

    it('a person with no active row in the case is left to today\'s rule', async () => {
        expect(await workMemberKeyRefusal(db({ member: false }) as any, CASE, USER, [WORK.CREATE_TASK])).toBeNull();
    });

    it('membership that cannot be read refuses (503)', async () => {
        expect((await workMemberKeyRefusal(db({ failMember: true }) as any, CASE, USER, [WORK.CREATE_TASK]))?.status).toBe(503);
    });
});

describe('the Reader card check is unchanged by the shared check', () => {
    it('a Reader key still answers with its own sentence and FDW rule', async () => {
        const r = await readerKeyRefusal(db({ on: [READER.CREATE_FACT], denied: ['FDW'], enforced: ['FDW'] }) as any, CASE, USER, [READER.CREATE_FACT]);
        expect((r?.body as any).cKey).toBe(READER.CREATE_FACT);
        expect((r?.body as any).message).toBe('You do not have permission to create Facts in this case.');
    });
});
