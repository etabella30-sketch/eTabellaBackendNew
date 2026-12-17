import 'reflect-metadata';
import { HttpException } from '@nestjs/common';
import {
  ANY_ACTIVE_TEAM_ROW_SQL,
  ANY_OPEN_TEAM_ROW_SQL,
  assertTeamMemberForCodeTable,
} from './code-table-access';
import { PresentController } from '../controllers/present/present.controller';
import { SetupController } from '../controllers/setup/setup.controller';
import { RemarkListReq, TypesReq } from '../interfaces/setup/setup.interface';
import { getMetadataStorage } from 'class-validator';

/*
 * Task 31 fix round 2 (fix1-M6; owner 2026-12-06 presentations "Yes, team only"). GET present/remark/list and GET
 * present/setup/getType return platform code tables (Codemaster 20 and 18), and the legacy presenter calls them with no
 * case id. They now go through the gate: their queries are typed with an optional nCaseid (the interceptor checks that
 * case when it is sent), and the handler itself requires a platform admin or a person on some team (an ACTIVE row; with
 * the switch on, one whose access has not ended). A signed-in person on no team gets 403 and the SP is not called.
 */
const ME = '11111111-1111-4111-8111-111111111111';

function db(answer: boolean | 'fail' | 'throw') {
  return {
    rowQuery: jest.fn(async () => {
      if (answer === 'throw') throw new Error('down');
      if (answer === 'fail') return { success: false, error: 'x' };
      return { success: true, data: [{ bMember: answer }] };
    }),
  };
}
const req = (isPlatformAdmin = false, userId: string | null = ME) => ({ etCaller: userId ? { userId, family: 'cloud-jwt', isPlatformAdmin } : undefined, isAdmin: isPlatformAdmin });
const status = async (p: Promise<unknown>) => p.then(() => 200, (e) => (e instanceof HttpException ? e.getStatus() : 'other'));

describe('code tables of the presentation app: team only (Task 31 fix round 2, fix1-M6)', () => {
  it('the texts: any active row; with the limit, any active row that has not ended', () => {
    expect(ANY_ACTIVE_TEAM_ROW_SQL).toContain(`t."nUserid" = $1::uuid AND t."cStatus" = 'A'`);
    expect(ANY_ACTIVE_TEAM_ROW_SQL).not.toContain('et_case_access_ended');
    expect(ANY_OPEN_TEAM_ROW_SQL).toContain('NOT public.et_case_access_ended($1::uuid, t."nCaseid")');
  });

  it('a person on a team is served; switch on asks the limit text, off the active-row text', async () => {
    const d1 = db(true);
    expect(await status(assertTeamMemberForCodeTable(d1, req(), () => true))).toBe(200);
    expect(d1.rowQuery).toHaveBeenCalledWith(ANY_OPEN_TEAM_ROW_SQL, [ME]);
    const d2 = db(true);
    expect(await status(assertTeamMemberForCodeTable(d2, req(), () => false))).toBe(200);
    expect(d2.rowQuery).toHaveBeenCalledWith(ANY_ACTIVE_TEAM_ROW_SQL, [ME]);
  });

  it('a signed-in person on no team (or only ended rows) is refused with 403', async () => {
    expect(await status(assertTeamMemberForCodeTable(db(false), req(), () => true))).toBe(403);
    expect(await status(assertTeamMemberForCodeTable(db(false), req(), () => false))).toBe(403);
  });

  it('no caller: 403 with no query; a platform admin: served with no query', async () => {
    const d = db(true);
    expect(await status(assertTeamMemberForCodeTable(d, req(false, null), () => true))).toBe(403);
    expect(await status(assertTeamMemberForCodeTable(d, req(true), () => true))).toBe(200);
    expect(d.rowQuery).not.toHaveBeenCalled();
  });

  it('a failed look-up is 503 (fail closed)', async () => {
    expect(await status(assertTeamMemberForCodeTable(db('fail'), req(), () => true))).toBe(503);
    expect(await status(assertTeamMemberForCodeTable(db('throw'), req(), () => true))).toBe(503);
  });

  it('both handlers check before the SP (refused: the SP is not called)', async () => {
    const present = { getRemarkList: jest.fn(async () => [{ x: 1 }]) };
    const setup = { getType: jest.fn(async () => [{ x: 1 }]) };
    const d = db(false);
    const pc = new PresentController(present as any, d as any);
    const sc = new SetupController(setup as any, d as any, {} as any);
    expect(await status(pc.getRemarkList({} as any, req() as any))).toBe(403);
    expect(await status(sc.getType({} as any, req() as any))).toBe(403);
    expect(present.getRemarkList).not.toHaveBeenCalled();
    expect(setup.getType).not.toHaveBeenCalled();

    const ok = db(true);
    const pc2 = new PresentController(present as any, ok as any);
    const sc2 = new SetupController(setup as any, ok as any, {} as any);
    expect(await pc2.getRemarkList({} as any, req() as any)).toEqual([{ x: 1 }]);
    expect(await sc2.getType({} as any, req() as any)).toEqual([{ x: 1 }]);
  });

  it('their queries are typed with an optional nCaseid (the interceptor checks it when sent)', () => {
    const props = (cls: Function) => getMetadataStorage().getTargetValidationMetadatas(cls, '', true, false).map((m) => m.propertyName);
    expect(props(RemarkListReq)).toEqual(expect.arrayContaining(['nCaseid', 'nMasterid']));
    expect(props(TypesReq)).toEqual(expect.arrayContaining(['nCaseid', 'nMasterid']));
  });
});
