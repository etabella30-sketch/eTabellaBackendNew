import { BadRequestException, ForbiddenException, InternalServerErrorException } from '@nestjs/common';
import { ADMIN, CASE_A, CASE_B, caseObjectWorld, INACTIVE, MEMBER, STRANGER } from '@app/global/testing/case-object-world';
import { ContactController } from './contact.controller';
import { TAG_OWN_SQL, TagController } from '../tag/tag.controller';

/*
 * Security finding V7 (permission audit 2026-12-08): contact/contactbuilder, contact/case/contactbuilder,
 * contact/companybuilder, contact/contactrolebuilder, contact/casecontact/rolebuilder and tag/tagBuilder hand the body
 * to procedures that edit ('E') and delete ('D') by the object's own id, in whatever case it is. Any signed-in account
 * could blank or delete another case's contact, company, contact role or tag. Rule now: anything but a create needs a
 * platform admin or an active member of the object's own case (a tag: also its owner).
 */

const IN_A = 'c0000000-0000-4000-8000-00000000000a';
const IN_B = 'c0000000-0000-4000-8000-00000000000b';
const NO_CASE = 'c0000000-0000-4000-8000-00000000000e';
const UNKNOWN = 'c0000000-0000-4000-8000-00000000000f';
const objects = { [IN_A]: CASE_A, [IN_B]: CASE_B, [NO_CASE]: null };

const routes = [
    ['contactBuilder', 'contact', 'nContactid', 'contact'],
    ['caseContactBuilder', 'contact', 'nContactid', 'contact'],
    ['companyBuilder', 'company', 'nCompanyid', 'company'],
    ['contactroleBuilder', 'contactRole', 'nCRoleid', 'contact role'],
    ['caseContactroleBuilder', 'contactRole', 'nCRoleid', 'contact role'],
] as const;

describe.each(routes)('contact %s: edit and delete need the object\'s own case (V7)', (route, kind, key, what) => {
    const world = caseObjectWorld({ [kind]: objects });
    const service = Object.fromEntries(routes.map(([name]) => [name, jest.fn(async () => ({ msg: 1, value: 'ok' }))]));
    const controller = new ContactController(service as never, { rowQuery: world.rowQuery } as never, world.gate as never);
    const run = (user: string | undefined, body: Record<string, unknown>) =>
        (controller[route] as (b: never) => Promise<unknown>).call(controller, { ...body, nMasterid: user } as never);

    beforeEach(() => jest.clearAllMocks());

    it.each(['E', 'D', undefined, 'X'])('permission %s: refuses a member of no case, an inactive row, another case, an unknown id and an object with no case', async (permission) => {
        for (const [user, id] of [[STRANGER, IN_A], [INACTIVE, IN_A], [MEMBER, IN_B], [MEMBER, UNKNOWN], [MEMBER, NO_CASE]]) {
            const call = run(user, { [key]: id, permission });
            await expect(call).rejects.toBeInstanceOf(ForbiddenException);
            await expect(call).rejects.toMatchObject({ response: { msg: -1, value: `You are not permitted to change this ${what}` } });
        }
        expect(service[route]).not.toHaveBeenCalled();
    });

    it.each(['E', 'D'])('permission %s: an active member of the object\'s case and a platform admin pass', async (permission) => {
        await expect(run(MEMBER, { [key]: IN_A, permission })).resolves.toEqual({ msg: 1, value: 'ok' });
        await expect(run(ADMIN, { [key]: IN_B, permission })).resolves.toEqual({ msg: 1, value: 'ok' });
        expect(service[route]).toHaveBeenCalledTimes(2);
        expect(world.lookups()[0]).toEqual([kind, MEMBER, [IN_A]]);
    });

    it('edit or delete without a usable id is a 400, nothing looked up', async () => {
        for (const id of [undefined, null, '', 'x', '00000000-0000-0000-0000-000000000000']) {
            await expect(run(MEMBER, { [key]: id, permission: 'D' })).rejects.toBeInstanceOf(BadRequestException);
        }
        expect(world.lookups()).toEqual([]);
        expect(service[route]).not.toHaveBeenCalled();
    });

    it('a failed look-up is a 500 and nothing is written', async () => {
        world.failNext();
        await expect(run(MEMBER, { [key]: IN_A, permission: 'E' })).rejects.toBeInstanceOf(InternalServerErrorException);
        expect(service[route]).not.toHaveBeenCalled();
    });

    it('a create (permission N) is passed on as before, with no object look-up', async () => {
        await expect(run(MEMBER, { nCaseid: CASE_A, permission: 'N' })).resolves.toEqual({ msg: 1, value: 'ok' });
        expect(world.lookups()).toEqual([]);
        expect(service[route]).toHaveBeenCalledTimes(1);
    });
});

describe('tag tagBuilder: edit and delete need the caller\'s own tag or the tag\'s case (V7)', () => {
    const world = caseObjectWorld({ tag: objects });
    const own = new Set<string>();
    let ownFails = false;
    const rowQuery = jest.fn(async (sql: string, params: unknown[]) => {
        if (sql === TAG_OWN_SQL) {
            if (ownFails) return { success: false, error: 'secret_table' };
            return { success: true, data: own.has(`${params[0]}|${params[1]}`) ? [{ '?column?': 1 }] : [] };
        }
        return world.rowQuery(sql, params as never);
    });
    const service = { tagBuilder: jest.fn(async () => ({ msg: 1, value: 'ok' })) };
    const controller = new TagController(service as never, { rowQuery } as never, world.gate as never);
    const run = (user: string | undefined, body: Record<string, unknown>) => controller.tagBuilder({ ...body, nMasterid: user } as never);

    beforeEach(() => { jest.clearAllMocks(); own.clear(); ownFails = false; });

    it.each(['E', 'D', undefined])('permission %s: refuses another person\'s tag of a case the caller is not an active member of', async (permission) => {
        for (const [user, id] of [[STRANGER, IN_A], [INACTIVE, IN_A], [MEMBER, IN_B], [MEMBER, UNKNOWN], [MEMBER, NO_CASE]]) {
            const call = run(user, { nTagid: id, permission });
            await expect(call).rejects.toBeInstanceOf(ForbiddenException);
            await expect(call).rejects.toMatchObject({ response: { msg: -1, value: 'You are not permitted to change this tag' } });
        }
        expect(service.tagBuilder).not.toHaveBeenCalled();
    });

    it('the tag\'s owner passes without a team row (a person served by a session assignment keeps their own tags)', async () => {
        own.add(`${IN_A}|${STRANGER}`);
        await expect(run(STRANGER, { nTagid: IN_A, permission: 'D' })).resolves.toEqual({ msg: 1, value: 'ok' });
        expect(world.lookups()).toEqual([]);
    });

    it('an active member of the tag\'s case and a platform admin pass', async () => {
        await expect(run(MEMBER, { nTagid: IN_A, permission: 'E' })).resolves.toEqual({ msg: 1, value: 'ok' });
        await expect(run(ADMIN, { nTagid: IN_B, permission: 'D' })).resolves.toEqual({ msg: 1, value: 'ok' });
    });

    it('edit or delete without a usable id is a 400; a failed owner look-up is a 500; nothing is written', async () => {
        await expect(run(MEMBER, { nTagid: 'x', permission: 'D' })).rejects.toBeInstanceOf(BadRequestException);
        await expect(run(MEMBER, { permission: 'E' })).rejects.toBeInstanceOf(BadRequestException);
        ownFails = true;
        const failed = run(MEMBER, { nTagid: IN_A, permission: 'D' });
        await expect(failed).rejects.toBeInstanceOf(InternalServerErrorException);
        await expect(failed).rejects.toMatchObject({ response: { msg: -1, value: 'Could not check access to this case' } });
        expect(service.tagBuilder).not.toHaveBeenCalled();
    });

    it('a create (permission N) is passed on as before', async () => {
        await expect(run(MEMBER, { nCaseid: CASE_A, cTag: 'x', permission: 'N' })).resolves.toEqual({ msg: 1, value: 'ok' });
        expect(rowQuery).not.toHaveBeenCalled();
    });
});
