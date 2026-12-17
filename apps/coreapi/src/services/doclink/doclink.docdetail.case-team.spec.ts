import { Logger, Type } from '@nestjs/common';
import { Caller } from '@app/api-kernel';
import { PgRowQuery, PgSpExecutor } from '@app/platform-cloud';
import { DOCLINK_VIEW_SQL } from '@app/permissions';
import { DOCLINK_OPS, DocLinkHttpModule, DocLinkOperations, DocLinkWrites } from '@app/rt-features/doclink';
import { ADMIN, CASE_A, CASE_B, caseObjectWorld, ENDED, INACTIVE, MEMBER, STRANGER } from '@app/global/testing/case-object-world';
import { IndividualModule } from '../../modules/individual/individual.module';

/*
 * coreapi GET doclink/docdetail (Task 20 fix round 1, review I1; owner 2026-12-05 "No, team only": a DocLink is never
 * shared outside the case's team). The route is the shared DocLinkController over the operations class IndividualModule
 * binds to DOCLINK_OPS; before this fix that was the shared DocLinkService, whose rule is the DocLink view rule alone
 * (owner or DMShared recipient), so a recipient who had left the team (no TeamRelation row) or whose row was switched
 * off still read the DocLink's text, targets and share list. Now each DocLink asked must also be in a case the caller is
 * an active member of (TeamRelation cStatus 'A'), or the caller a platform admin; the access limit of those cases runs
 * as on every coreapi read (403 case_access_ended while CASE_ACCESS_ENFORCE is on). A DocLink that fails the rule is
 * dropped, as the view rule already drops one: none left answers the SP's own empty cursors, the route's refusal body.
 * The class under test is the one the module really binds (read from IndividualModule's metadata); the database, the
 * access-limit gate and the host DbService (found through ModuleRef) are stand-ins.
 */

const DL_A = 'b0000000-0000-4000-8000-0000000000a1'; // CASE_A, owner MEMBER, shared with ENDED, INACTIVE, ADMIN
const DL_A_SHARED_OUT = 'b0000000-0000-4000-8000-0000000000a2'; // CASE_A, shared with STRANGER (no CASE_A row: removed)
const DL_B = 'b0000000-0000-4000-8000-0000000000b1'; // CASE_B (MEMBER is not on its team), shared with MEMBER
const OTHERS = 'b0000000-0000-4000-8000-0000000000a3'; // CASE_A, shared with nobody here

const AUDIENCE: Record<string, string[]> = {
    [DL_A]: [MEMBER, ENDED, INACTIVE, ADMIN],
    [DL_A_SHARED_OUT]: [MEMBER, STRANGER],
    [DL_B]: [STRANGER, MEMBER],
    [OTHERS]: [],
};
const DETAIL = [[{ nDocid: DL_A, jOText: 'secret text' }], [{ nDocid: DL_A, cFilename: 'secret.pdf' }], [{ docids: [DL_A], nUserid: MEMBER }]];
const NONE = [[], [], []];
const FETCH_FAILED = { msg: -1, value: 'Fetch failed' };

/** The class coreapi's IndividualModule binds to DOCLINK_OPS (the shared DocLinkHttpModule registration). */
function boundOperations(): Type<DocLinkOperations> {
    const imports: any[] = Reflect.getMetadata('imports', IndividualModule) ?? [];
    const docLink = imports.find((entry) => entry?.module === DocLinkHttpModule);
    const provider = (docLink?.providers ?? []).find((p: any) => p?.provide === DOCLINK_OPS);
    if (!provider?.useClass) throw new Error('IndividualModule binds no DOCLINK_OPS class');
    return provider.useClass;
}

const caller = (userId: string, isPlatformAdmin = false): Caller => ({ userId, family: 'cloud-jwt', isPlatformAdmin, caseScope: 'membership' });
const ask = (...ids: string[]) => ({ jDocids: JSON.stringify(ids), nMasterid: 'forged-by-client' });

function build() {
    const world = caseObjectWorld({ docLink: { [DL_A]: CASE_A, [DL_A_SHARED_OUT]: CASE_A, [DL_B]: CASE_B, [OTHERS]: CASE_A } });
    const rowQuery = jest.fn(async (sql: string, params: any[]): Promise<any> => {
        if (sql !== DOCLINK_VIEW_SQL) return world.rowQuery(sql, params);
        const [ids, user] = params as [string[], string];
        return { success: true, data: ids.filter((id) => AUDIENCE[id]?.includes(user)).map((nDocid) => ({ nDocid })) };
    });
    const executeRef = jest.fn(async (name: string) => {
        if (name === 'doc_detail') return { success: true, data: DETAIL };
        throw new Error(`unexpected SP ${name}`);
    });
    const db = { rowQuery, executeRef };
    const writes: DocLinkWrites = { insert: jest.fn(), remove: jest.fn() };
    const moduleRef = { get: jest.fn(() => db) };
    const Ops: any = boundOperations();
    const ops: DocLinkOperations = new Ops(new PgSpExecutor(db as any), new PgRowQuery(db as any), writes, world.gate, moduleRef);
    const spIds = () => executeRef.mock.calls.filter(([name]) => name === 'doc_detail').map(([, p]: any[]) => JSON.parse(p.jDocids));
    return { ops, world, rowQuery, executeRef, spIds };
}

describe('coreapi GET doclink/docdetail: the DocLink view rule, then an active member of its case or a platform admin', () => {
    const saved = process.env.CASE_ACCESS_ENFORCE;
    beforeEach(() => {
        process.env.CASE_ACCESS_ENFORCE = 'true';
        jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);
        jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
    });
    afterEach(() => {
        if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
        jest.restoreAllMocks();
    });

    it('serves an active member who owns or was shared the DocLink, the same rows as before, after the access limit of its case', async () => {
        const { ops, world, spIds } = build();
        await expect(ops.detail(caller(MEMBER), ask(DL_A, DL_A_SHARED_OUT))).resolves.toEqual(DETAIL);
        expect(spIds()).toEqual([[DL_A, DL_A_SHARED_OUT]]);
        expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
    });

    it('a recipient who is no longer on the case team (no row) gets the empty cursors; et_doc_detail never runs', async () => {
        const { ops, executeRef } = build();
        await expect(ops.detail(caller(STRANGER), ask(DL_A_SHARED_OUT))).resolves.toEqual(NONE);
        expect(executeRef).not.toHaveBeenCalled();
    });

    it('a recipient whose team row is inactive gets the empty cursors; et_doc_detail never runs', async () => {
        const { ops, executeRef } = build();
        await expect(ops.detail(caller(INACTIVE), ask(DL_A))).resolves.toEqual(NONE);
        expect(executeRef).not.toHaveBeenCalled();
    });

    it('a mixed list keeps only the DocLinks of cases the caller is an active member of (each id on its own)', async () => {
        const { ops, spIds } = build();
        await expect(ops.detail(caller(MEMBER), ask(DL_B, DL_A, OTHERS))).resolves.toEqual(DETAIL);
        expect(spIds()).toEqual([[DL_A]]);
    });

    it('serves a platform admin the view rule allows (a recipient), on no team, the access limit not asked', async () => {
        const { ops, world, spIds } = build();
        await expect(ops.detail(caller(ADMIN, true), ask(DL_A))).resolves.toEqual(DETAIL);
        expect(spIds()).toEqual([[DL_A]]);
        expect(world.gate.check).not.toHaveBeenCalled();
    });

    it('an ended member gets the access-limit 403 while the limit is on, and runs no SP; with the switch off the read is served', async () => {
        const on = build();
        await expect(on.ops.detail(caller(ENDED), ask(DL_A))).rejects.toMatchObject({ status: 403, response: { cCode: 'case_access_ended', nCaseid: CASE_A } });
        expect(on.executeRef).not.toHaveBeenCalled();
        delete process.env.CASE_ACCESS_ENFORCE;
        const off = build();
        await expect(off.ops.detail(caller(ENDED), ask(DL_A))).resolves.toEqual(DETAIL);
    });

    it('a failed case look-up answers the route\'s failure row with no database text, and runs no SP', async () => {
        const { ops, world, executeRef } = build();
        world.failNext();
        const res = await ops.detail(caller(MEMBER), ask(DL_A));
        expect(res).toEqual(FETCH_FAILED);
        expect(JSON.stringify(res)).not.toMatch(/ECONNREFUSED|secret_table|select/i);
        expect(executeRef).not.toHaveBeenCalled();
    });

    it('keeps the answers that need no look-up: a bad jDocids is the failure row; no id that could match, or no caller, is the empty cursors', async () => {
        const { ops, rowQuery, executeRef } = build();
        await expect(ops.detail(caller(MEMBER), { jDocids: 'not json' } as any)).resolves.toEqual(FETCH_FAILED);
        await expect(ops.detail(caller(MEMBER), { jDocids: '["x"]' } as any)).resolves.toEqual(NONE);
        await expect(ops.detail(caller(undefined as any), ask(DL_A))).resolves.toEqual(NONE);
        expect(rowQuery).not.toHaveBeenCalled();
        expect(executeRef).not.toHaveBeenCalled();
    });
});
