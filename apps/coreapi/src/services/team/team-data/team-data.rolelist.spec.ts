import { BadRequestException, ValidationPipe } from '@nestjs/common';
import { TeamDataService } from './team-data.service';
import { roleListReq } from 'apps/coreapi/src/interfaces/team.interface';

const CASE = '11111111-1111-4111-8111-111111111111';
const CALLER = '33333333-3333-4333-8333-333333333333';
const CUSTOM = '44444444-4444-4444-8444-444444444444';
const BASE = '8632ee5c-e854-411c-b83d-c21656ad39ac';

describe('TeamDataService getRoles (GET team-data/rolelist)', () => {
    let executeRef: jest.Mock;
    let service: TeamDataService;

    beforeEach(() => {
        executeRef = jest.fn(async () => ({ success: true, data: [[{ nRoleid: BASE, cRole: 'Case Admin', cRStatus: 'A', bCustom: false, nBaseRoleid: null }]] }));
        service = new TeamDataService({ executeRef } as any);
    });

    it('passes nCaseid and the caller (nMasterid) to et_rolelist and returns its rows', async () => {
        const rows = [
            { nRoleid: BASE, cRole: 'Case Admin', cRStatus: 'A', bCustom: false, nBaseRoleid: null },
            { nRoleid: CUSTOM, cRole: 'Junior Counsel', cRStatus: 'A', bCustom: true, nBaseRoleid: BASE },
        ];
        executeRef.mockResolvedValueOnce({ success: true, data: [rows] });
        await expect(service.getRoles({ nCaseid: CASE, nMasterid: CALLER })).resolves.toEqual(rows);
        expect(executeRef).toHaveBeenCalledTimes(1);
        expect(executeRef).toHaveBeenCalledWith('rolelist', { nCaseid: CASE, nMasterid: CALLER });
    });

    it('sends only nCaseid and nMasterid, never another key of the query object', async () => {
        await service.getRoles({ nCaseid: CASE, nMasterid: CALLER, ref: 2, cExtra: 'x' } as any);
        const sent = executeRef.mock.calls[0][1];
        expect(Object.keys(sent).sort()).toEqual(['nCaseid', 'nMasterid']);
    });

    it('still works with no query (the legacy call): no case, so the five defaults', async () => {
        await expect(service.getRoles()).resolves.toEqual([{ nRoleid: BASE, cRole: 'Case Admin', cRStatus: 'A', bCustom: false, nBaseRoleid: null }]);
        expect(executeRef).toHaveBeenCalledWith('rolelist', {});
        const sent = executeRef.mock.calls[0][1];
        expect(sent.nCaseid).toBeUndefined();
        expect(sent.nMasterid).toBeUndefined();
    });

    it('works with only the caller (no nCaseid)', async () => {
        await service.getRoles({ nMasterid: CALLER });
        expect(executeRef).toHaveBeenCalledWith('rolelist', { nMasterid: CALLER });
    });

    it('reports a database failure as before', async () => {
        executeRef.mockResolvedValueOnce({ success: false, error: 'down' });
        await expect(service.getRoles({ nCaseid: CASE, nMasterid: CALLER })).resolves.toEqual({ msg: -1, value: 'Failed to fetch', error: 'down' });
    });
});

describe('roleListReq validation (main.ts global pipe options)', () => {
    const pipe = new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true });
    const check = (query: object) => pipe.transform(query, { type: 'query', metatype: roleListReq });

    it('accepts no query, a case id, and the caller', async () => {
        await expect(check({})).resolves.toEqual({});
        await expect(check({ nCaseid: CASE })).resolves.toEqual({ nCaseid: CASE });
        await expect(check({ nCaseid: CASE, nMasterid: CALLER })).resolves.toEqual({ nCaseid: CASE, nMasterid: CALLER });
    });

    it('refuses a case id that is not a UUID and an unknown key', async () => {
        await expect(check({ nCaseid: 'case-1' })).rejects.toBeInstanceOf(BadRequestException);
        await expect(check({ nCaseid: CASE, nTeamid: CASE })).rejects.toBeInstanceOf(BadRequestException);
    });
});
