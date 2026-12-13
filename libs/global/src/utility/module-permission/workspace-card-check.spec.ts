import { ADVANCED_MODE_KEY, ADVANCED_NOT_ALLOWED } from '@app/permissions';
import { WORK_UIMODE_ROUTE, workCardVerdict, workFactTasksRoute, workIdList, workLookups } from './workspace-card-check';
import { WORK, WORK_DENIED } from './workspace-keys';

const CASE = '11111111-1111-4111-8111-111111111111';
const USER = '22222222-2222-4222-8222-222222222222';
const FACT = '33333333-3333-4333-8333-333333333333';
const noLookups = { task: jest.fn() };

describe('Workspace card shared check', () => {
    it('the Advanced mode lock (@app/permissions) uses the card\'s key and sentence', () => {
        expect(ADVANCED_MODE_KEY).toBe(WORK.ADVANCED);
        expect(ADVANCED_NOT_ALLOWED).toBe(WORK_DENIED[WORK.ADVANCED]);
    });

    it('the uimode route asks Use Advanced mode only for a switch to Advanced', async () => {
        expect(await WORK_UIMODE_ROUTE.plan({ nCaseid: CASE, cUIMode: 'A' }, noLookups, USER)).toEqual({ keys: [WORK.ADVANCED], cases: [CASE], refs: [] });
        for (const cUIMode of ['E', undefined, 'a']) expect(await WORK_UIMODE_ROUTE.plan({ nCaseid: CASE, cUIMode }, noLookups, USER)).toBe('none');
    });

    it('a fact task read asks View tasks in the fact\'s stored case, never a body case', async () => {
        const route = workFactTasksRoute('factsheet/tasks');
        expect(route).toEqual(expect.objectContaining({ method: 'GET', path: 'factsheet/tasks', base: WORK.VIEW_TASKS }));
        expect(await route.plan({ nFSid: FACT.toUpperCase(), nCaseid: CASE }, noLookups, USER)).toEqual({ keys: [WORK.VIEW_TASKS], cases: [], refs: [{ kind: 'fact', ids: [FACT] }] });
    });

    it('id lists: JSON text or an array; anything else none', () => {
        expect(workIdList(JSON.stringify([FACT, 'x', 7]))).toEqual([FACT]);
        expect(workIdList([FACT])).toEqual([FACT]);
        expect(workIdList('not json')).toEqual([]);
        expect(workIdList({ a: 1 })).toEqual([]);
    });

    it('workCardVerdict: no signed-in user is refused naming the route key, with no read', async () => {
        const db = { rowQuery: jest.fn(), executeRef: jest.fn() };
        expect(await workCardVerdict(db as any, WORK_UIMODE_ROUTE, { nCaseid: CASE, cUIMode: 'A' }, undefined))
            .toEqual({ status: 403, body: expect.objectContaining({ cKey: WORK.ADVANCED, value: WORK_DENIED[WORK.ADVANCED] }) });
        expect(db.rowQuery).not.toHaveBeenCalled();
    });

    it('workCardVerdict: a plan that throws is a 503, never a pass', async () => {
        const db = { rowQuery: jest.fn(), executeRef: jest.fn() };
        const broken = { ...WORK_UIMODE_ROUTE, plan: async () => { throw new Error('boom'); } };
        expect((await workCardVerdict(db as any, broken, {}, USER))?.status).toBe(503);
    });

    it('workLookups: a task read that fails is down; a missing task is null', async () => {
        const failing = workLookups({ rowQuery: jest.fn(async () => ({ success: false, error: 'x' })), executeRef: jest.fn() } as any);
        expect(await failing.task(FACT)).toBe('down');
        const empty = workLookups({ rowQuery: jest.fn(async () => ({ success: true, data: [] })), executeRef: jest.fn() } as any);
        expect(await empty.task(FACT)).toBeNull();
    });
});
