import { ForbiddenException, ServiceUnavailableException } from '@nestjs/common';
import { CASE_ACCESS_ADMIN_SQL, CASE_ACCESS_ENFORCE_ENV } from '@app/global/case-access';
import { CASE_ACCESS_CHECK_UNAVAILABLE_CODE, CASE_ACCESS_ENDED_CODE, CASE_ACCESS_REVOKED_CODE } from '@app/permissions';
import { WORKSPACE_VIEW_CASE_SQL, WorkspaceService } from './workspace.service';
import { WorkspaceController } from '../../controllers/workspace/workspace.controller';

const ME = '11111111-1111-4111-8111-111111111111';
const VIEW = '33333333-3333-4333-8333-333333333333';
const CASE = '44444444-4444-4444-8444-444444444444';
const DELETED = [{ msg: 1, value: 'Deleted' }];

/**
 * Workspace card W5 (owner option (a), 2026-12-13): DELETE workspace/views names only the view, so the case access
 * interceptor found no case. The service now finds the view's case and asks the gate what the interceptor asks on
 * GET / POST workspace/views (@CaseAccessSessionRoute 'case').
 */
function build(opts: { verdict?: any; view?: any; admin?: any; gate?: 'missing' | 'throws' } = {}) {
    const db = {
        rowQuery: jest.fn(async (sql: string) => {
            if (sql === WORKSPACE_VIEW_CASE_SQL) {
                const view = opts.view ?? { success: true, data: [{ nCaseid: CASE }] };
                if (typeof view === 'function') return view();
                return view;
            }
            if (sql === CASE_ACCESS_ADMIN_SQL) return opts.admin ?? { success: true, data: [{ bAdmin: false }] };
            throw new Error(`unexpected query ${sql}`);
        }),
        executeRef: jest.fn(async (name: string) => {
            if (name === 'workspace_view_delete') return { success: true, data: [DELETED] };
            throw new Error(`unexpected SP ${name}`);
        }),
    };
    const gate = opts.gate === 'missing' ? undefined : {
        check: jest.fn(async () => {
            if (opts.gate === 'throws') throw new Error('gate down');
            return opts.verdict ?? { kind: 'pass' };
        }),
    };
    const svc = new WorkspaceService(db as any, undefined, gate as any);
    return { svc, db, gate, ctrl: new WorkspaceController(svc) };
}

const spCalls = (db: { executeRef: jest.Mock }) => db.executeRef.mock.calls.map((c) => c[0]);
const body = () => ({ nWVid: VIEW, nMasterid: ME }) as any;

describe('coreapi DELETE workspace/views: the view\'s case is checked like the other view routes (Workspace card W5)', () => {
    const saved = process.env[CASE_ACCESS_ENFORCE_ENV];
    afterEach(() => {
        if (saved === undefined) delete process.env[CASE_ACCESS_ENFORCE_ENV]; else process.env[CASE_ACCESS_ENFORCE_ENV] = saved;
        jest.restoreAllMocks();
    });

    it('reads the view\'s stored case by id', () => {
        expect(WORKSPACE_VIEW_CASE_SQL).toMatch(/FROM "WorkspaceView" v WHERE v\."nWVid" = \$1::uuid/);
        expect(WORKSPACE_VIEW_CASE_SQL).toMatch(/v\."nCaseid"::text AS "nCaseid"/);
    });

    it.each([
        ['no team row in the case', { kind: 'no_access', nCaseid: CASE }],
        ['only inactive team rows (removed)', { kind: 'revoked', nCaseid: CASE }],
    ])('403 and nothing deleted for a person with %s', async (_label, verdict) => {
        const { svc, db, gate } = build({ verdict });
        const refused = svc.deleteView(body(), false);
        await expect(refused).rejects.toBeInstanceOf(ForbiddenException);
        await expect(refused).rejects.toMatchObject({ response: { cCode: CASE_ACCESS_REVOKED_CODE, nCaseid: CASE } });
        expect(gate!.check).toHaveBeenCalledWith({ userId: ME, isAdmin: false }, [{ nCaseid: CASE }], { noAccess: true, assignment: 'case', limit: false });
        expect(db.rowQuery).toHaveBeenCalledWith(WORKSPACE_VIEW_CASE_SQL, [VIEW]);
        expect(spCalls(db)).toEqual([]);
    });

    it('with the access limit switched on, an ended access is 403 and the gate checks the limit', async () => {
        process.env[CASE_ACCESS_ENFORCE_ENV] = 'true';
        const { svc, db, gate } = build({ verdict: { kind: 'ended', nCaseid: CASE } });
        await expect(svc.deleteView(body(), false)).rejects.toMatchObject({ response: { cCode: CASE_ACCESS_ENDED_CODE } });
        expect(gate!.check).toHaveBeenCalledWith({ userId: ME, isAdmin: false }, [{ nCaseid: CASE }], { noAccess: true, assignment: 'case' });
        expect(spCalls(db)).toEqual([]);
    });

    it('with the switch off, an ended answer never refuses (as the interceptor)', async () => {
        delete process.env[CASE_ACCESS_ENFORCE_ENV];
        const { svc, db } = build({ verdict: { kind: 'ended', nCaseid: CASE } });
        await expect(svc.deleteView(body(), false)).resolves.toEqual(DELETED[0]);
        expect(spCalls(db)).toEqual(['workspace_view_delete']);
    });

    it('an active member (or one assigned to a session of the case) deletes as before', async () => {
        const { svc, db } = build({ verdict: { kind: 'pass', assigned: true } });
        await expect(svc.deleteView(body(), false)).resolves.toEqual(DELETED[0]);
        expect(db.executeRef).toHaveBeenCalledWith('workspace_view_delete', { nWVid: VIEW, nMasterid: ME });
    });

    it('a platform admin passes without a gate call; an unknown admin answer is read from UserMaster', async () => {
        const told = build({ verdict: { kind: 'no_access', nCaseid: CASE } });
        await expect(told.svc.deleteView(body(), true)).resolves.toEqual(DELETED[0]);
        expect(told.gate!.check).not.toHaveBeenCalled();

        const looked = build({ verdict: { kind: 'no_access', nCaseid: CASE }, admin: { success: true, data: [{ bAdmin: true }] } });
        await expect(looked.svc.deleteView(body(), undefined)).resolves.toEqual(DELETED[0]);
        expect(looked.db.rowQuery).toHaveBeenCalledWith(CASE_ACCESS_ADMIN_SQL, [ME]);
        expect(looked.gate!.check).not.toHaveBeenCalled();

        const notAdmin = build({ verdict: { kind: 'no_access', nCaseid: CASE } });
        await expect(notAdmin.svc.deleteView(body(), undefined)).rejects.toBeInstanceOf(ForbiddenException);
    });

    it('a view that does not exist goes to the procedure unchecked (it deletes nothing and says so)', async () => {
        const { svc, db, gate } = build({ view: { success: true, data: [] }, verdict: { kind: 'no_access', nCaseid: CASE } });
        await expect(svc.deleteView(body(), false)).resolves.toEqual(DELETED[0]);
        expect(gate!.check).not.toHaveBeenCalled();
        expect(spCalls(db)).toEqual(['workspace_view_delete']);
    });

    it.each([
        ['the view lookup fails', { view: { success: false, error: 'db down' } }],
        ['the view lookup throws', { view: () => { throw new Error('boom'); } }],
        ['the gate throws', { gate: 'throws' as const }],
        ['the gate is not wired', { gate: 'missing' as const }],
        ['the admin lookup fails', { admin: { success: false, error: 'db down' }, isAdmin: undefined }],
    ])('503 and nothing deleted when %s', async (_label, opts: any) => {
        const { svc, db } = build(opts);
        const refused = svc.deleteView(body(), 'isAdmin' in opts ? opts.isAdmin : false);
        await expect(refused).rejects.toBeInstanceOf(ServiceUnavailableException);
        await expect(refused).rejects.toMatchObject({ response: { cCode: CASE_ACCESS_CHECK_UNAVAILABLE_CODE } });
        expect(spCalls(db)).toEqual([]);
    });

    it('the controller hands the caller\'s admin answer to the service', async () => {
        const { ctrl, gate } = build({ verdict: { kind: 'no_access', nCaseid: CASE } });
        await expect(ctrl.deleteView(body(), true)).resolves.toEqual(DELETED[0]);
        expect(gate!.check).not.toHaveBeenCalled();
        await expect(ctrl.deleteView(body(), false)).rejects.toBeInstanceOf(ForbiddenException);
    });
});
