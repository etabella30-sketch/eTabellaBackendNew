import { BadRequestException, InternalServerErrorException } from '@nestjs/common';
import { ADMIN, CASE_A, CASE_B, caseObjectWorld, MEMBER } from '@app/global/testing/case-object-world';
import { CONTACT_LINK_CASES_SQL, CONTACT_LINK_NOT_IN_CASE, ContactController } from './contact.controller';

/*
 * Finding P2 (Presentation card, 2026-12-13): et_case_contactbuilder / et_contactbuilder store the body's nCompanyid and
 * nRoleid as they are, so a participant could be given another case's organisation or role. Rule now: on a create ('N')
 * the organisation and role must be stored in the body's case; on an edit, in the stored contact's case. A delete and
 * the 'null' sentinel are not looked at. 400 before anything is written; 500 when the look-up fails.
 */

const CONTACT_A = 'c0000000-0000-4000-8000-00000000000a';
const COMPANY_A = 'd0000000-0000-4000-8000-00000000000a';
const COMPANY_B = 'd0000000-0000-4000-8000-00000000000b';
const ROLE_A = 'e0000000-0000-4000-8000-00000000000a';
const ROLE_B = 'e0000000-0000-4000-8000-00000000000b';
const UNKNOWN = 'f0000000-0000-4000-8000-00000000000f';
const STORED: Record<string, string> = { [COMPANY_A]: CASE_A, [COMPANY_B]: CASE_B, [ROLE_A]: CASE_A, [ROLE_B]: CASE_B };

function setup(failLinks = false) {
    const world = caseObjectWorld({ contact: { [CONTACT_A]: CASE_A } });
    const linkCalls: any[][] = [];
    const rowQuery = jest.fn(async (sql: string, params: any[]) => {
        if (sql === CONTACT_LINK_CASES_SQL) {
            linkCalls.push(params);
            if (failLinks) return { success: false, error: 'down' };
            return { success: true, data: [{ company: STORED[params[0]] ?? null, role: STORED[params[1]] ?? null }] };
        }
        return world.rowQuery(sql, params);
    });
    const service = { contactBuilder: jest.fn(async () => ({ msg: 1 })), caseContactBuilder: jest.fn(async () => ({ msg: 1 })) };
    const controller = new ContactController(service as never, { rowQuery } as never, world.gate as never);
    return { controller, service, linkCalls };
}

describe.each(['contactBuilder', 'caseContactBuilder'] as const)('contact %s: organisation and role of the participant\'s case (P2)', (route) => {
    const call = (c: ContactController, body: Record<string, unknown>) =>
        (c[route] as (b: never) => Promise<unknown>).call(c, body as never);

    it('a create naming the case\'s own organisation and role passes', async () => {
        const { controller, service } = setup();
        await expect(call(controller, { nMasterid: MEMBER, nCaseid: CASE_A, permission: 'N', nCompanyid: COMPANY_A, nRoleid: ROLE_A })).resolves.toEqual({ msg: 1 });
        expect(service[route]).toHaveBeenCalledTimes(1);
    });

    it.each([
        ['another case\'s organisation', { nCompanyid: COMPANY_B, nRoleid: ROLE_A }],
        ['another case\'s role', { nCompanyid: COMPANY_A, nRoleid: ROLE_B }],
        ['an unknown organisation', { nCompanyid: UNKNOWN }],
        ['an unknown role', { nRoleid: UNKNOWN }],
    ])('a create naming %s: 400, nothing written', async (_what, links) => {
        const { controller, service } = setup();
        const p = call(controller, { nMasterid: MEMBER, nCaseid: CASE_A, permission: 'N', ...links });
        await expect(p).rejects.toBeInstanceOf(BadRequestException);
        await expect(p).rejects.toMatchObject({ response: { msg: -1, value: CONTACT_LINK_NOT_IN_CASE } });
        expect(service[route]).not.toHaveBeenCalled();
    });

    it('an edit is checked against the stored contact\'s case, not the body\'s', async () => {
        const { controller, service } = setup();
        const p = call(controller, { nMasterid: MEMBER, nCaseid: CASE_B, nContactid: CONTACT_A, permission: 'E', nCompanyid: COMPANY_B });
        await expect(p).rejects.toBeInstanceOf(BadRequestException);
        await expect(call(controller, { nMasterid: MEMBER, nCaseid: CASE_B, nContactid: CONTACT_A, permission: 'E', nCompanyid: COMPANY_A })).resolves.toEqual({ msg: 1 });
        expect(service[route]).toHaveBeenCalledTimes(1);
    });

    it('the \'null\' sentinel, no link and a delete are not looked up', async () => {
        const { controller, service, linkCalls } = setup();
        await call(controller, { nMasterid: MEMBER, nCaseid: CASE_A, permission: 'N', nCompanyid: 'null', nRoleid: 'null' });
        await call(controller, { nMasterid: MEMBER, nCaseid: CASE_A, permission: 'N' });
        await call(controller, { nMasterid: MEMBER, nContactid: CONTACT_A, permission: 'D', nCompanyid: COMPANY_B });
        expect(linkCalls).toEqual([]);
        expect(service[route]).toHaveBeenCalledTimes(3);
    });

    it('a create naming a link without a usable case: 400', async () => {
        const { controller, service } = setup();
        await expect(call(controller, { nMasterid: MEMBER, permission: 'N', nCompanyid: COMPANY_A })).rejects.toBeInstanceOf(BadRequestException);
        expect(service[route]).not.toHaveBeenCalled();
    });

    it('a failed look-up is a 500 and nothing is written', async () => {
        const { controller, service } = setup(true);
        await expect(call(controller, { nMasterid: MEMBER, nCaseid: CASE_A, permission: 'N', nCompanyid: COMPANY_A })).rejects.toBeInstanceOf(InternalServerErrorException);
        expect(service[route]).not.toHaveBeenCalled();
    });

    it('a platform admin is held to the same rule', async () => {
        const { controller } = setup();
        await expect(call(controller, { nMasterid: ADMIN, nCaseid: CASE_A, permission: 'N', nCompanyid: COMPANY_B })).rejects.toBeInstanceOf(BadRequestException);
    });
});
