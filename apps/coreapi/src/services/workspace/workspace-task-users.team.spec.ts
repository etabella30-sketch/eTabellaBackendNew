import { InternalServerErrorException, Logger } from '@nestjs/common';
import { TASK_ASSIGNABLE_SQL } from '../task/task-access';
import { WorkspaceService } from './workspace.service';

/*
 * Workspace card W1 (plan 2026-12-13-workspace-card, owner D5 (a)): GET workspace/tasks/users (the assignee picker)
 * lists only the people the caller may give a task to: active members of the caller's team on the case (a super admin
 * with no active team row: any active member). Filtered here whatever et_workspace_task_users answers (before
 * 2026-12-13b it lists every TeamRelation row of the case).
 */
const ME = '11111111-1111-4111-8111-111111111111';
const MATE = '22222222-2222-4222-8222-222222222222';
const STRANGER = '33333333-3333-4333-8333-333333333333';
const ENDED = '55555555-5555-4555-8555-555555555555';
const CASE = '44444444-4444-4444-8444-444444444444';
const person = (nUserid: string, cFname: string) => ({ nUserid, cFname, cLname: 'X', cProfile: null });

function service(assignable: string[] | 'down') {
    const executeRef = jest.fn(async () => ({ success: true, data: [[person(MATE, 'Ann'), person(STRANGER, 'Bob'), person(ME, 'Cy'), person(ENDED, 'Di')]] }));
    const rowQuery = jest.fn(async (text: string, params: any[]) => {
        if (text !== TASK_ASSIGNABLE_SQL) throw new Error('unexpected query');
        if (assignable === 'down') return { success: false, error: 'connect ECONNREFUSED' };
        return { success: true, data: (params[2] as string[]).filter((id) => assignable.includes(id)).map((nUserid) => ({ nUserid })) };
    });
    return { svc: new WorkspaceService({ executeRef, rowQuery } as any), executeRef, rowQuery };
}

describe('coreapi assignee picker keeps to the caller\'s team (Workspace card W1)', () => {
    beforeEach(() => jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined));
    afterEach(() => jest.restoreAllMocks());

    it('lists only the assignable people, in the procedure\'s order', async () => {
        const { svc, rowQuery } = service([MATE, ME]);
        expect(await svc.getDataByFunction({ nCaseid: CASE, nMasterid: ME } as any, 'workspace_task_users')).toEqual([person(MATE, 'Ann'), person(ME, 'Cy')]);
        expect(rowQuery).toHaveBeenCalledWith(TASK_ASSIGNABLE_SQL, [CASE, ME, [MATE, STRANGER, ME, ENDED]]);
    });

    it('a failed look-up is an error, never the whole case', async () => {
        const { svc } = service('down');
        await expect(svc.getDataByFunction({ nCaseid: CASE, nMasterid: ME } as any, 'workspace_task_users')).rejects.toBeInstanceOf(InternalServerErrorException);
    });

    it('other lists are not filtered by it', async () => {
        const { svc, rowQuery } = service([]);
        await svc.getDataByFunction({ nCaseid: CASE, nMasterid: ME } as any, 'workspace_contact_list');
        expect(rowQuery).not.toHaveBeenCalled();
    });
});
