import { ForbiddenException, InternalServerErrorException, Logger } from '@nestjs/common';
import { FACT_EDIT_TARGET_SQL, FACT_LINKS_SQL } from '@app/permissions';
import { FactService } from './fact.service';
import { FactController } from '../../controllers/fact/fact.controller';

/*
 * Task 31 fix round 4 (Medium open item): coreapi fact/factupdate (public.et_fact_update rewrites FMContact from jC,
 * FMTasks from jT and adds FMLinks for the jL entries without an nFMLid) and fact/quickfactupdate
 * (realtime.et_fact_quick_update rewrites FMContact from jContacts). After the edit right (bCanEdit), the ids they would
 * ADD must be of the fact's case (tasks: editable by the caller; FACT_LINKS_SQL, as create), and a session assignee (no
 * active team row) may only edit their own unshared fact and send no link field. 403 / 500 before the write.
 */
const ME = '11111111-1111-4111-8111-111111111111';
const FACT = '55555555-5555-4555-8555-555555555555';
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const DOC = '33333333-3333-4333-8333-333333333333';
const TASK = '66666666-6666-4666-8666-666666666666';
const CONTACT = '77777777-7777-4777-8777-777777777777';
const OLD_LINK = '88888888-8888-4888-8888-888888888888';

const memberRow = { nCaseid: CASE, bOwner: true, bMember: true, bShared: false, jDocs: [], jTasks: [], jContacts: [] };

function build(target: object | 'fail', counts: object | 'fail' = { nDocs: 0, nTasks: 0, nContacts: 0 }) {
    const db = {
        executeRef: jest.fn(async (name: string) => {
            if (name === 'fact_permissions') return { success: true, data: [[{ nFSid: FACT, nUserid: ME, bCanView: true, bCanEdit: true, bCanReshare: true }]] };
            if (name === 'fact_update') return { success: true, data: [[{ msg: 1, value: 'Updated', jNotify: [] }]] };
            if (name === 'fact_quick_update') return { success: true, data: [[{ msg: 1, value: 'Updated' }]] };
            return { success: true, data: [[]] };
        }),
        rowQuery: jest.fn(async (text: string) => {
            if (text === FACT_EDIT_TARGET_SQL) return target === 'fail' ? { success: false, error: 'db down' } : { success: true, data: [target] };
            if (text === FACT_LINKS_SQL) return counts === 'fail' ? { success: false, error: 'db down' } : { success: true, data: [counts] };
            return { success: true, data: [] };
        }),
    };
    const svc = new FactService(db as any, { sendNotification: jest.fn() } as any);
    return { svc, db, ctrl: new FactController(svc) };
}
const full = (over: Record<string, unknown> = {}) => ({
    nFSid: FACT, nMasterid: ME, jU: '[]', jC: '[]', jT: '[]', jL: '[]', jIssue: '[]', jTexts: '[]', ...over,
}) as any;
const quick = (contacts: unknown[] = []) => ({ nFSid: FACT, nMasterid: ME, jContacts: JSON.stringify(contacts), jIssue: '[]', jTexts: '[]' }) as any;
const wrote = (db: any, sp: string) => db.executeRef.mock.calls.some((c: any[]) => c[0] === sp);
const linkCall = (db: any) => db.rowQuery.mock.calls.find((c: any[]) => c[0] === FACT_LINKS_SQL);

describe('coreapi fact edit routes: link fields (Task 31 fix round 4)', () => {
    beforeEach(() => jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined));
    afterEach(() => jest.restoreAllMocks());

    it('factupdate: a member adding a document (new jL entry), task or contact of another case gets 403, nothing written', async () => {
        for (const over of [
            { jL: JSON.stringify([[null, DOC, []]]) },
            { jT: JSON.stringify([TASK]) },
            { jC: JSON.stringify([CONTACT]) },
        ]) {
            const { svc, db } = build(memberRow, { nDocs: 0, nTasks: 0, nContacts: 0 });
            await expect(svc.factUpdate(full(over))).rejects.toBeInstanceOf(ForbiddenException);
            expect(wrote(db, 'fact_update')).toBe(false);
        }
    });

    it('factupdate: only new links are checked (an entry with its nFMLid is the fact\'s own link, kept as is)', async () => {
        const { svc, db } = build(memberRow, { nDocs: 1, nTasks: 1, nContacts: 1 });
        await svc.factUpdate(full({ jL: JSON.stringify([[null, DOC, []], [OLD_LINK, OLD_LINK, []]]), jT: JSON.stringify([TASK]), jC: JSON.stringify([CONTACT]) }));
        expect(linkCall(db)?.[1]).toEqual([CASE, ME, [DOC], [TASK], [CONTACT], false]);
        expect(wrote(db, 'fact_update')).toBe(true);
    });

    it('factupdate: a session assignee may not send a link field, nor edit their own shared fact', async () => {
        for (const [row, over] of [
            [{ ...memberRow, bMember: false }, { jC: JSON.stringify([CONTACT]) }],
            [{ ...memberRow, bMember: false, bShared: true }, {}],
        ] as const) {
            const { svc, db } = build(row, { nDocs: 1, nTasks: 1, nContacts: 1 });
            await expect(svc.factUpdate(full(over))).rejects.toBeInstanceOf(ForbiddenException);
            expect(wrote(db, 'fact_update')).toBe(false);
        }
    });

    it('factupdate: a session assignee edits their own unshared fact with no link field', async () => {
        const { svc, db } = build({ ...memberRow, bMember: false });
        await svc.factUpdate(full());
        expect(wrote(db, 'fact_update')).toBe(true);
    });

    describe('Task 31 fix round 5 (R4-I2): factupdate jU (et_fact_update replaces FMShared from it)', () => {
        const OTHER = '99999999-9999-4999-8999-999999999999';

        it('a session assignee whose jU names another user gets 403 and nothing is written', async () => {
            for (const jU of [[OTHER], [ME, OTHER]]) {
                const { svc, db } = build({ ...memberRow, bMember: false });
                await expect(svc.factUpdate(full({ jU: JSON.stringify(jU) }))).rejects.toBeInstanceOf(ForbiddenException);
                expect(wrote(db, 'fact_update')).toBe(false);
            }
        });

        it('a session assignee with an empty jU, or one naming only themself, is served', async () => {
            for (const jU of ['[]', JSON.stringify([ME])]) {
                const { svc, db } = build({ ...memberRow, bMember: false });
                await svc.factUpdate(full({ jU }));
                expect(wrote(db, 'fact_update')).toBe(true);
            }
        });

        it('a member is unchanged: a jU naming another user is written', async () => {
            const { svc, db } = build(memberRow);
            await svc.factUpdate(full({ jU: JSON.stringify([OTHER]) }));
            const call: any[] | undefined = (db.executeRef.mock.calls as any[][]).find((c) => c[0] === 'fact_update');
            expect(call?.[1]?.jU).toBe(JSON.stringify([OTHER]));
        });
    });

    it('quickfactupdate: a member adding a contact of another case gets 403; a failed look-up 500; nothing written', async () => {
        let built = build(memberRow, { nDocs: 0, nTasks: 0, nContacts: 0 });
        await expect(built.svc.quickfactUpdate(quick([CONTACT]))).rejects.toBeInstanceOf(ForbiddenException);
        expect(wrote(built.db, 'fact_quick_update')).toBe(false);
        built = build('fail');
        await expect(built.svc.quickfactUpdate(quick())).rejects.toBeInstanceOf(InternalServerErrorException);
        expect(wrote(built.db, 'fact_quick_update')).toBe(false);
    });

    it('the routes hand the verified caller to the check and let the 403 through (a platform admin asks with $6 true)', async () => {
        const { ctrl, db } = build({ ...memberRow, bMember: false }, { nDocs: 0, nTasks: 1, nContacts: 0 });
        const req = { etCaller: { userId: ME, family: 'cloud-jwt', isPlatformAdmin: true, caseScope: 'membership' } } as any;
        const err = await ctrl.factupdate(full({ jT: JSON.stringify([TASK]), jC: JSON.stringify([CONTACT]) }), req).then(() => null, (e: any) => e);
        expect(err?.getStatus?.()).toBe(403);
        expect(linkCall(db)?.[1]).toEqual([CASE, ME, [], [TASK], [CONTACT], true]);
        expect(wrote(db, 'fact_update')).toBe(false);
    });
});
