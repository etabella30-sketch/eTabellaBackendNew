import { PRES, PRES_DENIED } from '@app/global/utility/module-permission/presentation-keys';
import { PresentationCardMiddleware } from './presentation-card.middleware';

const CASE = '11111111-1111-4111-8111-111111111111';
const OTHER_CASE = '33333333-3333-4333-8333-333333333333';
const USER = '22222222-2222-4222-8222-222222222222';
const CONTACT = '44444444-4444-4444-8444-444444444444';
const COMPANY = '55555555-5555-4555-8555-555555555555';
const ROLE = '66666666-6666-4666-8666-666666666666';

interface Opts {
    on?: Record<string, string[]>; // case -> keys on
    member?: string[]; // cases where USER is an active member (default: every case)
    refCase?: Record<string, string>; // object id -> case
    denied?: string[]; // old codes denied to USER (jPermission)
    enforced?: string[]; // old codes whose switch is on (jEnforced)
    fail?: 'ref' | 'key' | 'old';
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
            calls.push(`member ${params[0]}`);
            return { success: true, data: [{ ok: (o.member ?? [CASE, OTHER_CASE]).includes(params[0]) }] };
        }),
        executeRef: jest.fn(async () => {
            calls.push('old');
            if (o.fail === 'old') return { success: false, error: 'down' };
            return { success: true, data: [[{ jPermission: o.denied ?? [], jEnforced: o.enforced ?? [] }]] };
        }),
    };
}

function run(db: any, method: string, url: string, src: Record<string, unknown>, isAdmin = false) {
    const req: any = { method, originalUrl: url, isAdmin, body: method === 'GET' ? undefined : src, query: method === 'GET' ? src : {} };
    const res: any = { status: jest.fn(() => res), json: jest.fn(() => res) };
    const next = jest.fn();
    return new PresentationCardMiddleware(db).use(req, res, next).then(() => ({ res, next }));
}

const ALL_ON = [PRES.ADD, PRES.EDIT, PRES.DELETE, PRES.CREATE_ROLE_ORG, PRES.EXPORT];
const refusedWith = (res: any, key: string) => {
    expect(res.status).toHaveBeenCalledWith(403);
    expect(res.json).toHaveBeenCalledWith(expect.objectContaining({ msg: -1, cCode: 'permission_denied', cKey: key, message: PRES_DENIED[key as keyof typeof PRES_DENIED] }));
};

describe('PresentationCardMiddleware (coreapi)', () => {
    it('lets a route of no card through without a query', async () => {
        const db = stubDb();
        const { next } = await run(db, 'GET', '/contact/getcontactlistx', { nCaseid: CASE, nMasterid: USER });
        expect(next).toHaveBeenCalled();
        expect(db.rowQuery).not.toHaveBeenCalled();
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('lets a super admin through without a query', async () => {
        const db = stubDb();
        const { next } = await run(db, 'POST', '/contact/case/contactbuilder', { nCaseid: CASE, nMasterid: USER, permission: 'N' }, true);
        expect(next).toHaveBeenCalled();
        expect(db.rowQuery).not.toHaveBeenCalled();
    });

    describe('View participants (old code CT, switch rule) on the participant reads', () => {
        const reads: [string, Record<string, unknown>][] = [
            ['/contact/getcontactlist', { nCaseid: CASE }],
            ['/contact/contactfiles', { nCaseid: CASE, nContactid: CONTACT }],
            ['/contact/getcompanylist', { nCaseid: CASE }],
            ['/contact/getcontactrole', { nCaseid: CASE }],
            ['/contact/getcontact/caseroles', { nCaseid: CASE }],
            ['/contact/getcontact/companylist', { nCaseid: CASE }],
            ['/contact/mentiontag/exists', { nCaseid: CASE }],
            ['/workspace/contacts', { nCaseid: CASE }],
            ['/workspace/participants/list', { nCaseid: CASE }],
            ['/workspace/participants/companies', { nCaseid: CASE }],
            ['/workspace/participants/factlinks', { nCaseid: CASE }],
        ];
        it.each(reads)('GET %s: CT denied and its switch on -> 403 view_participants', async (url, q) => {
            const db = stubDb({ denied: ['CT'], enforced: ['CT'], refCase: { [CONTACT]: CASE } });
            const { res, next } = await run(db, 'GET', url, { ...q, nMasterid: USER });
            expect(next).not.toHaveBeenCalled();
            refusedWith(res, PRES.VIEW);
        });
        it.each(reads)('GET %s: CT denied but its switch off -> passes', async (url, q) => {
            const db = stubDb({ denied: ['CT'], enforced: [], refCase: { [CONTACT]: CASE } });
            const { next } = await run(db, 'GET', url, { ...q, nMasterid: USER });
            expect(next).toHaveBeenCalled();
        });

        it('getcontactdetail takes the case of the stored contact', async () => {
            const db = stubDb({ denied: ['CT'], enforced: ['CT'], refCase: { [CONTACT]: OTHER_CASE }, member: [OTHER_CASE] });
            const { res } = await run(db, 'GET', '/contact/getcontactdetail', { nContactid: CONTACT, nMasterid: USER });
            refusedWith(res, PRES.VIEW);
            expect(db.calls).toEqual(expect.arrayContaining([`ref ${CONTACT}`, `member ${OTHER_CASE}`]));
        });

        it('a person with no active team row in the case keeps today\'s rule', async () => {
            const db = stubDb({ denied: ['CT'], enforced: ['CT'], member: [] });
            const { next } = await run(db, 'GET', '/contact/getcontactlist', { nCaseid: CASE, nMasterid: USER });
            expect(next).toHaveBeenCalled();
        });

        it('the old-code row cannot be read -> 503 Try again', async () => {
            const db = stubDb({ fail: 'old' });
            const { res, next } = await run(db, 'GET', '/workspace/participants/list', { nCaseid: CASE, nMasterid: USER });
            expect(next).not.toHaveBeenCalled();
            expect(res.status).toHaveBeenCalledWith(503);
        });
    });

    describe('participant writes: the key follows the permission', () => {
        for (const path of ['/contact/case/contactbuilder', '/contact/contactbuilder']) {
            it(`${path} 'N' -> Add participant in the body's case`, async () => {
                const db = stubDb({ on: { [CASE]: ALL_ON.filter((k) => k !== PRES.ADD) } });
                const { res, next } = await run(db, 'POST', path, { nCaseid: CASE, nMasterid: USER, permission: 'N' });
                expect(next).not.toHaveBeenCalled();
                refusedWith(res, PRES.ADD);
            });
            it(`${path} 'E' -> Edit participant in the stored contact's case`, async () => {
                const db = stubDb({ on: { [CASE]: ALL_ON, [OTHER_CASE]: ALL_ON.filter((k) => k !== PRES.EDIT) }, refCase: { [CONTACT]: OTHER_CASE } });
                const { res, next } = await run(db, 'POST', path, { nCaseid: CASE, nContactid: CONTACT, nMasterid: USER, permission: 'E' });
                expect(next).not.toHaveBeenCalled();
                refusedWith(res, PRES.EDIT);
            });
            it(`${path} 'D' -> Delete participant in the stored contact's case`, async () => {
                const db = stubDb({ on: { [CASE]: ALL_ON, [OTHER_CASE]: ALL_ON.filter((k) => k !== PRES.DELETE) }, refCase: { [CONTACT]: OTHER_CASE } });
                const { res } = await run(db, 'POST', path, { nCaseid: CASE, nContactid: CONTACT, nMasterid: USER, permission: 'D' });
                refusedWith(res, PRES.DELETE);
            });
            it(`${path} any other permission is an edit`, async () => {
                const db = stubDb({ on: { [CASE]: ALL_ON.filter((k) => k !== PRES.EDIT) }, refCase: { [CONTACT]: CASE } });
                const { res } = await run(db, 'POST', path, { nCaseid: CASE, nContactid: CONTACT, nMasterid: USER, permission: 'X' });
                refusedWith(res, PRES.EDIT);
            });
        }

        it('a write also needs View participants (CT) by its switch rule', async () => {
            const db = stubDb({ on: { [CASE]: ALL_ON }, denied: ['CT'], enforced: ['CT'] });
            const { res } = await run(db, 'POST', '/contact/case/contactbuilder', { nCaseid: CASE, nMasterid: USER, permission: 'N' });
            refusedWith(res, PRES.ADD);
        });

        it('passes a write whose keys are on in every case it reaches', async () => {
            const db = stubDb({ on: { [CASE]: ALL_ON }, refCase: { [CONTACT]: CASE } });
            const { next } = await run(db, 'POST', '/contact/case/contactbuilder', { nCaseid: CASE, nContactid: CONTACT, nMasterid: USER, permission: 'E' });
            expect(next).toHaveBeenCalled();
        });

        it("contactdelete without 'E' -> Delete, in the stored contact's case (no nCaseid in its body)", async () => {
            const db = stubDb({ on: { [OTHER_CASE]: ALL_ON.filter((k) => k !== PRES.DELETE) }, refCase: { [CONTACT]: OTHER_CASE } });
            const { res } = await run(db, 'POST', '/contact/contactdelete', { nContactid: CONTACT, nMasterid: USER, permission: 'D' });
            refusedWith(res, PRES.DELETE);
        });

        it("contactdelete with 'E' -> Edit", async () => {
            const db = stubDb({ on: { [CASE]: ALL_ON.filter((k) => k !== PRES.EDIT) }, refCase: { [CONTACT]: CASE } });
            const { res } = await run(db, 'POST', '/contact/contactdelete', { nContactid: CONTACT, nMasterid: USER, permission: 'E' });
            refusedWith(res, PRES.EDIT);
        });

        it('the stored case cannot be read -> 503', async () => {
            const db = stubDb({ on: { [CASE]: ALL_ON }, fail: 'ref' });
            const { res } = await run(db, 'POST', '/contact/case/contactbuilder', { nCaseid: CASE, nContactid: CONTACT, nMasterid: USER, permission: 'D' });
            expect(res.status).toHaveBeenCalledWith(503);
        });
    });

    describe('roles and organisations', () => {
        const creates = ['/contact/casecontact/rolebuilder', '/contact/contactrolebuilder', '/contact/companybuilder'];
        it.each(creates)("%s 'N' -> Create role or organisation", async (path) => {
            const db = stubDb({ on: { [CASE]: ALL_ON.filter((k) => k !== PRES.CREATE_ROLE_ORG) } });
            const { res, next } = await run(db, 'POST', path, { nCaseid: CASE, nMasterid: USER, permission: 'N' });
            expect(next).not.toHaveBeenCalled();
            refusedWith(res, PRES.CREATE_ROLE_ORG);
        });
        it.each(creates)("%s 'E' / 'D' keep today's rule (no key)", async (path) => {
            const db = stubDb({ on: {} });
            const { next } = await run(db, 'POST', path, { nCaseid: CASE, nCRoleid: ROLE, nCompanyid: COMPANY, nMasterid: USER, permission: 'E' });
            expect(next).toHaveBeenCalled();
            expect(db.rowQuery).not.toHaveBeenCalled();
        });
    });

    it('the token user, never one the body names: no token user -> refused', async () => {
        const db = stubDb({ on: { [CASE]: ALL_ON } });
        const { res } = await run(db, 'POST', '/contact/case/contactbuilder', { nCaseid: CASE, permission: 'N' });
        refusedWith(res, PRES.ADD);
    });
});
