import { BadRequestException, ForbiddenException, InternalServerErrorException, Logger } from '@nestjs/common';
import { TASK_FACT_CASES_SQL, TASK_FACT_OTHER_CASE, WorkspaceService } from './workspace.service';
import { WorkspaceController } from '../../controllers/workspace/workspace.controller';
import { TASK_ACCESS_SQL } from '../task/task-access';
import { MAX_FACT_IDS } from '../fact/fact-access';

const ME = '11111111-1111-4111-8111-111111111111';
const OWNER = '22222222-2222-4222-8222-222222222222';
const TASK = '99999999-9999-4999-8999-999999999999';
const MINE = '55555555-5555-4555-8555-555555555555';
const EDITABLE = '66666666-6666-4666-8666-666666666666';
const VIEW_ONLY = '77777777-7777-4777-8777-777777777777';
const HIDDEN = '88888888-8888-4888-8888-888888888888';
const GONE = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
const ELSEWHERE = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';
const CASE_A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const CASE_B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

/** TASK_ACCESS_SQL's row for ME on TASK (a task of CASE_A). */
const taskRow = (over: Record<string, unknown> = {}) =>
    ({ success: true, data: [{ bAdmin: false, bMember: true, bCreator: true, bAssignee: false, jAssignees: [], nCaseid: CASE_A, ...over }] });

/** Each fact's stored case: ELSEWHERE is a fact of another case; GONE does not exist. */
const CASES: Record<string, string> = { [MINE]: CASE_A, [EDITABLE]: CASE_A, [VIEW_ONLY]: CASE_A, [HIDDEN]: CASE_A, [ELSEWHERE]: CASE_B };

/** et_fact_permissions answers per fact, for ME. */
const FACTS: Record<string, any> = {
    [MINE]: { success: true, data: [[{ nFSid: MINE, nUserid: ME, bCanView: true, bCanEdit: true }]] },
    [EDITABLE]: { success: true, data: [[{ nFSid: EDITABLE, nUserid: OWNER, bCanView: true, bCanEdit: true }]] },
    [VIEW_ONLY]: { success: true, data: [[{ nFSid: VIEW_ONLY, nUserid: OWNER, bCanView: true, bCanEdit: null }]] },
    [HIDDEN]: { success: true, data: [[{ nFSid: HIDDEN, nUserid: OWNER, bCanView: false, bCanEdit: null }]] },
    [ELSEWHERE]: { success: true, data: [[{ nFSid: ELSEWHERE, nUserid: ME, bCanView: true, bCanEdit: true }]] },
};

function build(opts: { task?: any; facts?: Record<string, any>; cases?: any } = {}) {
    const task = opts.task ?? taskRow();
    const facts = { ...FACTS, ...(opts.facts ?? {}) };
    const cases = opts.cases ?? ((ids: string[]) => ({
        success: true,
        data: ids.filter((id) => CASES[id.toLowerCase()]).map((id) => ({ nFSid: id.toLowerCase(), nCaseid: CASES[id.toLowerCase()] })),
    }));
    const db = {
        executeRef: jest.fn(async (name: string, params: any) => {
            if (name === 'fact_permissions') return facts[params.nFSid] ?? { success: true, data: [[]] };
            if (name === 'workspace_task_factlink') return { success: true, data: [[{ msg: 1, value: 'Linked' }]] };
            throw new Error(`unexpected SP ${name}`);
        }),
        rowQuery: jest.fn(async (sql: string, params: any[]) => {
            const answer = sql === TASK_ACCESS_SQL ? task : sql === TASK_FACT_CASES_SQL ? cases : null;
            if (answer === null) throw new Error(`unexpected query ${sql}`);
            return typeof answer === 'function' ? answer(sql === TASK_FACT_CASES_SQL ? params[0] : params) : answer;
        }),
    };
    const svc = new WorkspaceService(db as any);
    return { svc, db, ctrl: new WorkspaceController(svc) };
}

const spNames = (db: { executeRef: jest.Mock }) => db.executeRef.mock.calls.map((c) => c[0]);
const link = (ids: unknown, over: Record<string, any> = {}) =>
    ({ nTaskid: TASK, jFactids: typeof ids === 'string' ? ids : JSON.stringify(ids), nMasterid: ME, ...over }) as any;

describe('coreapi POST workspace/tasks/factlink: the caller may edit the task, and edit every fact of its case', () => {
    beforeEach(() => jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined));
    afterEach(() => jest.restoreAllMocks());

    it('403 and nothing linked when the task is not the caller\'s (not its creator or assignee)', async () => {
        const { ctrl, db } = build({ task: taskRow({ bCreator: false, bAssignee: false }) });
        await expect(ctrl.linkTaskFacts(link([MINE]))).rejects.toBeInstanceOf(ForbiddenException);
        expect(db.rowQuery).toHaveBeenCalledWith(TASK_ACCESS_SQL, [TASK, ME]);
        expect(spNames(db)).not.toContain('workspace_task_factlink');
    });

    it('W3: 403 and nothing linked when the creator is no longer an active member of the task\'s case', async () => {
        const { ctrl, db } = build({ task: taskRow({ bMember: false }) });
        await expect(ctrl.linkTaskFacts(link([MINE]))).rejects.toBeInstanceOf(ForbiddenException);
        expect(spNames(db)).toEqual([]);
    });

    it('W3: an assignee who is an active member links; so does a platform admin who neither made nor holds the task', async () => {
        for (const task of [taskRow({ bCreator: false, bAssignee: true }), taskRow({ bAdmin: true, bMember: false, bCreator: false })]) {
            const { ctrl, db } = build({ task });
            await expect(ctrl.linkTaskFacts(link([MINE]))).resolves.toEqual([{ msg: 1, value: 'Linked' }]);
            expect(spNames(db)).toContain('workspace_task_factlink');
        }
    });

    it('W3: 403 and nothing linked when one fact is of another case, even alongside facts of the task\'s case', async () => {
        const { ctrl, db } = build();
        const refused = ctrl.linkTaskFacts(link([MINE, ELSEWHERE, EDITABLE]));
        await expect(refused).rejects.toBeInstanceOf(ForbiddenException);
        await expect(refused).rejects.toMatchObject({ response: { msg: -1, value: TASK_FACT_OTHER_CASE } });
        expect(db.rowQuery).toHaveBeenCalledWith(TASK_FACT_CASES_SQL, [[MINE, ELSEWHERE, EDITABLE]]);
        expect(spNames(db)).not.toContain('workspace_task_factlink');
    });

    it('W3: a platform admin may not link a fact of another case either', async () => {
        const { ctrl, db } = build({ task: taskRow({ bAdmin: true, bCreator: false }) });
        await expect(ctrl.linkTaskFacts(link([ELSEWHERE]))).rejects.toBeInstanceOf(ForbiddenException);
        expect(spNames(db)).not.toContain('workspace_task_factlink');
    });

    it('W3: 403 and nothing linked when the task\'s case is unknown', async () => {
        const { ctrl, db } = build({ task: taskRow({ nCaseid: null }) });
        await expect(ctrl.linkTaskFacts(link([MINE]))).rejects.toBeInstanceOf(ForbiddenException);
        expect(spNames(db)).not.toContain('workspace_task_factlink');
    });

    it('W3: the case of a fact is read from FactMaster, by id', () => {
        expect(TASK_FACT_CASES_SQL).toMatch(/FROM "FactMaster" f WHERE f\."nFSid" = ANY\(\$1::uuid\[\]\)/);
        expect(TASK_FACT_CASES_SQL).toMatch(/f\."nCaseid"::text AS "nCaseid"/);
    });

    it('403 (not 404, so the dialog does not blame an old server) and nothing linked when one fact does not exist', async () => {
        const { ctrl, db } = build();
        await expect(ctrl.linkTaskFacts(link([MINE, GONE]))).rejects.toBeInstanceOf(ForbiddenException);
        expect(spNames(db)).not.toContain('workspace_task_factlink');
    });

    it.each([
        ['view-only', VIEW_ONLY],
        ['not shared', HIDDEN],
    ])('403 and nothing linked when one fact is %s, even alongside editable ones', async (_label, bad) => {
        const { ctrl, db } = build();
        await expect(ctrl.linkTaskFacts(link([MINE, bad, EDITABLE]))).rejects.toBeInstanceOf(ForbiddenException);
        expect(db.executeRef).toHaveBeenCalledWith('fact_permissions', { nUserid: ME, nFSid: bad });
        expect(spNames(db)).not.toContain('workspace_task_factlink');
    });

    it('403 with no caller, before any fact lookup', async () => {
        const { ctrl, db } = build();
        await expect(ctrl.linkTaskFacts(link([MINE], { nMasterid: undefined }))).rejects.toBeInstanceOf(ForbiddenException);
        expect(db.rowQuery).not.toHaveBeenCalled();
        expect(spNames(db)).toEqual([]);
    });

    it('500 and nothing linked when the task lookup fails or throws, or a fact lookup fails', async () => {
        for (const task of [{ success: false, error: 'db down' }, () => { throw new Error('boom'); }]) {
            const { ctrl, db } = build({ task });
            await expect(ctrl.linkTaskFacts(link([MINE]))).rejects.toBeInstanceOf(InternalServerErrorException);
            expect(spNames(db)).not.toContain('workspace_task_factlink');
        }
        const { ctrl, db } = build({ facts: { [EDITABLE]: { success: false, error: 'db down' } } });
        await expect(ctrl.linkTaskFacts(link([MINE, EDITABLE]))).rejects.toBeInstanceOf(InternalServerErrorException);
        expect(spNames(db)).not.toContain('workspace_task_factlink');
    });

    it('W3: 500 and nothing linked when the facts\' cases cannot be read', async () => {
        for (const cases of [{ success: false, error: 'db down' }, () => { throw new Error('boom'); }]) {
            const { ctrl, db } = build({ cases });
            await expect(ctrl.linkTaskFacts(link([MINE]))).rejects.toBeInstanceOf(InternalServerErrorException);
            expect(spNames(db)).not.toContain('workspace_task_factlink');
        }
    });

    it.each([
        ['not JSON', 'nope'],
        ['not an array', JSON.stringify(MINE)],
        ['a non-UUID entry', JSON.stringify([MINE, '1 or 1=1'])],
        ['a non-string entry', JSON.stringify([MINE, 42])],
    ])('400 and nothing run when jFactids is %s', async (_label, raw) => {
        const { ctrl, db } = build();
        await expect(ctrl.linkTaskFacts(link(raw))).rejects.toBeInstanceOf(BadRequestException);
        expect(db.rowQuery).not.toHaveBeenCalled();
        expect(spNames(db)).toEqual([]);
    });

    it(`400 and nothing run for more than ${MAX_FACT_IDS} facts`, async () => {
        const many = Array.from({ length: MAX_FACT_IDS + 1 }, (_, i) => `00000000-0000-4000-8000-${String(i).padStart(12, '0')}`);
        const { ctrl, db } = build();
        await expect(ctrl.linkTaskFacts(link(many))).rejects.toBeInstanceOf(BadRequestException);
        expect(spNames(db)).toEqual([]);
    });

    it('a task creator or assignee links facts they own or may edit; duplicates are checked and sent once', async () => {
        const { ctrl, db } = build();
        await expect(ctrl.linkTaskFacts(link([MINE, EDITABLE, MINE.toUpperCase()]))).resolves.toEqual([{ msg: 1, value: 'Linked' }]);
        expect(spNames(db).filter((n) => n === 'fact_permissions')).toHaveLength(2);
        expect(db.executeRef).toHaveBeenCalledWith('workspace_task_factlink', expect.objectContaining({
            nTaskid: TASK,
            nMasterid: ME,
            jFactids: JSON.stringify([MINE, EDITABLE]),
        }));
    });

    it('an empty list still needs the task, and links nothing', async () => {
        const refused = build({ task: taskRow({ bCreator: false, bAssignee: false }) });
        await expect(refused.ctrl.linkTaskFacts(link([]))).rejects.toBeInstanceOf(ForbiddenException);

        const { ctrl, db } = build();
        await expect(ctrl.linkTaskFacts(link([]))).resolves.toEqual([{ msg: 1, value: 'Linked' }]);
        expect(spNames(db)).toEqual(['workspace_task_factlink']);
    });
});
