import { PRES, PRES_DENIED } from '@app/global/utility/module-permission/presentation-keys';
import { PRESENTATION_RT_ROUTES, PresentationCardMiddleware, presentationRtRouteOf } from './presentation-card.middleware';

const CASE = '11111111-1111-4111-8111-111111111111';
const USER = '22222222-2222-4222-8222-222222222222';

function stubDb(o: { denied?: string[]; enforced?: string[]; member?: boolean; fail?: boolean } = {}) {
    return {
        rowQuery: jest.fn(async () => ({ success: true, data: [{ ok: o.member ?? true }] })),
        executeRef: jest.fn(async () => (o.fail ? { success: false, error: 'down' }
            : { success: true, data: [[{ jPermission: o.denied ?? [], jEnforced: o.enforced ?? [] }]] })),
    };
}

function run(db: any, req: Record<string, unknown>) {
    const full: any = { method: 'GET', originalUrl: `/contact/getcontactlist?nCaseid=${CASE}`, query: { nCaseid: CASE }, user: { userId: USER }, ...req };
    const res: any = { status: jest.fn(() => res), json: jest.fn(() => res) };
    const next = jest.fn();
    return new PresentationCardMiddleware(db).use(full, res, next).then(() => ({ res, next }));
}

describe('PresentationCardMiddleware (realtime-server): the participant list', () => {
    it('has one route: GET contact/getcontactlist asks View participants', () => {
        expect(PRESENTATION_RT_ROUTES.map((r) => [r.method, r.path, r.base])).toEqual([['GET', 'contact/getcontactlist', PRES.VIEW]]);
        expect(presentationRtRouteOf('GET', '/contact/getcontactlist?nCaseid=x')?.path).toBe('contact/getcontactlist');
        expect(presentationRtRouteOf('POST', '/contact/getcontactlist')).toBeUndefined();
    });

    it('CT denied and its switch on: 403 view_participants, the list is not read', async () => {
        const db = stubDb({ denied: ['CT'], enforced: ['CT'] });
        const { res, next } = await run(db, {});
        expect(next).not.toHaveBeenCalled();
        expect(res.status).toHaveBeenCalledWith(403);
        expect(res.json).toHaveBeenCalledWith(expect.objectContaining({ cCode: 'permission_denied', cKey: PRES.VIEW, message: PRES_DENIED[PRES.VIEW] }));
    });

    it('CT denied but its switch off: passes', async () => {
        const { next } = await run(stubDb({ denied: ['CT'], enforced: [] }), {});
        expect(next).toHaveBeenCalled();
    });

    it('a venue box relay (req.edge) and a super admin keep today\'s rules, nothing read', async () => {
        for (const extra of [{ edge: { boxId: 'b' } }, { isAdmin: true }]) {
            const db = stubDb({ denied: ['CT'], enforced: ['CT'] });
            const { next } = await run(db, extra);
            expect(next).toHaveBeenCalled();
            expect(db.rowQuery).not.toHaveBeenCalled();
            expect(db.executeRef).not.toHaveBeenCalled();
        }
    });

    it('the token user, never a query nMasterid: no signed-in user -> refused', async () => {
        const { res } = await run(stubDb(), { user: undefined, query: { nCaseid: CASE, nMasterid: USER } });
        expect(res.status).toHaveBeenCalledWith(403);
    });

    it('the old-code row cannot be read: 503', async () => {
        const { res } = await run(stubDb({ fail: true }), {});
        expect(res.status).toHaveBeenCalledWith(503);
    });

    it('another route of the controller is let through without a query', async () => {
        const db = stubDb();
        const { next } = await run(db, { originalUrl: '/contact/other' });
        expect(next).toHaveBeenCalled();
        expect(db.rowQuery).not.toHaveBeenCalled();
    });
});
