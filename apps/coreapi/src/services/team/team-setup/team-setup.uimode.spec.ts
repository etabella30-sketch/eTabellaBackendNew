import { ADVANCED_ALLOWED_SQL } from '@app/permissions';
import { TeamSetupService } from './team-setup.service';

const USER = '10000000-0000-4000-8000-000000000001';
const CASE = '20000000-0000-4000-8000-000000000001';

/** Workspace card D4 (plan 2026-12-13): GET team-setup/uimode tells the effective mode. */
function service(stored: Record<string, unknown>, allowed: boolean | 'down') {
    const executeRef = jest.fn(async () => ({ success: true, data: [[{ ...stored }]] }));
    const rowQuery = jest.fn(async () => (allowed === 'down' ? { success: false, error: 'connect ECONNREFUSED 10.0.0.9' } : { success: true, data: [{ ok: allowed }] }));
    const svc = new TeamSetupService({ executeRef, rowQuery } as any, {} as any, {} as any, {} as any);
    return { svc, executeRef, rowQuery };
}

describe('coreapi GET team-setup/uimode tells the effective mode (Workspace card D4)', () => {
    it('a stored Advanced without Use Advanced mode is told as Essential', async () => {
        const { svc, rowQuery } = service({ msg: 1, value: 'Case mode', cUIMode: 'A' }, false);
        expect(await svc.getUiMode({ nCaseid: CASE, nMasterid: USER } as any)).toEqual({ msg: 1, value: 'Case mode', cUIMode: 'E' });
        expect(rowQuery).toHaveBeenCalledWith(ADVANCED_ALLOWED_SQL, [USER, CASE]);
    });

    it('a stored Advanced with the key stays Advanced; a stored Essential needs no key read', async () => {
        const allowed = service({ msg: 1, value: 'Case mode', cUIMode: 'A' }, true);
        expect((await allowed.svc.getUiMode({ nCaseid: CASE, nMasterid: USER } as any)).cUIMode).toBe('A');
        const essential = service({ msg: 1, value: 'Case mode', cUIMode: 'E' }, false);
        expect((await essential.svc.getUiMode({ nCaseid: CASE, nMasterid: USER } as any)).cUIMode).toBe('E');
        expect(essential.rowQuery).not.toHaveBeenCalled();
    });

    it('a refusal of the procedure is passed on untouched', async () => {
        const { svc, rowQuery } = service({ msg: -1, value: 'Case access is required', cUIMode: null }, false);
        expect(await svc.getUiMode({ nCaseid: CASE, nMasterid: USER } as any)).toEqual({ msg: -1, value: 'Case access is required', cUIMode: null });
        expect(rowQuery).not.toHaveBeenCalled();
    });

    it('a failed key read does not report an unconfirmed mode, and carries no database text', async () => {
        const { svc } = service({ msg: 1, value: 'Case mode', cUIMode: 'A' }, 'down');
        const res = await svc.getUiMode({ nCaseid: CASE, nMasterid: USER } as any);
        expect(res).toEqual({ msg: -1, value: 'Could not read the current case mode' });
        expect(JSON.stringify(res)).not.toContain('ECONNREFUSED');
    });
});
