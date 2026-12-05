import { ForbiddenException } from '@nestjs/common';
import { CASE_OBJECTS_ACCESS_SQL } from '@app/permissions';
import { FactService } from './fact.service';

const ME = '11111111-1111-4111-8111-111111111111';
const OTHER = '22222222-2222-4222-8222-222222222222';
const HID = '66666666-6666-4666-8666-666666666666';
const CASE = '33333333-3333-4333-8333-333333333333';
const SES = '44444444-4444-4444-8444-444444444444';

/**
 * Task 26 (quick-mark deletes; refusals: quick-mark.delete.case-team.spec.ts): the case team rule runs first, here the
 * caller is an active member of every mark's case (bAdmin: a platform admin, as the SQL reports it).
 */
const team = (params: any[], bAdmin: boolean) => ({
  success: true,
  data: params[1].map((id: string) => ({ nRefid: id, nCaseid: CASE, bAdmin, bMember: true, bEnded: false })),
});

function build(owner: any = { success: true, data: [{ nUserid: ME }] }, bAdmin = false) {
  const db = {
    executeRef: jest.fn().mockResolvedValue({ success: true, data: [{ msg: 1 }] }),
    rowQuery: jest.fn(async(sql:string, params:any[] = [])=>sql === CASE_OBJECTS_ACCESS_SQL.quickMark ? team(params, bAdmin)
      : sql.includes('"QfactLegacyConversion"') ? {success:true,data:[]} : owner),
  };
  return { svc: new FactService(db as any, {} as any), db };
}

describe('FactService quick marks', () => {
  it('refuses legacy deletion of a converted QFACT without touching its enriched data',async()=>{
    const {svc,db}=build();const lookup=db.rowQuery.getMockImplementation()!;
    db.rowQuery.mockImplementation(async (sql, params)=>sql.includes('"QfactLegacyConversion"')?{success:true,data:[{nFSid:HID}]}:lookup(sql, params));
    expect(await svc.deleteHighlights({nHid:HID,nMasterid:ME},'D')).toMatchObject({msg:-1,value:expect.stringContaining('QFACT')});
    expect(db.executeRef).not.toHaveBeenCalled();
  });
  it('insert owns the mark by the token user, ignoring a client nUserid', async () => {
    const { svc, db } = build();
    await svc.insertHighlights({ nUserid: OTHER, nMasterid: ME, nCaseid: CASE, nSessionid: SES, cNote: 'n', cPageno: '1', cLineno: '2', cTime: '00:00' } as any, 'I', { userId: ME, isAdmin: false });
    expect(db.executeRef).toHaveBeenCalledWith('qmark_handler', expect.objectContaining({ nUserid: ME, permission: 'I' }), 'realtime');
  });

  it('insert refuses without an authenticated user', async () => {
    const { svc, db } = build();
    const res = await svc.insertHighlights({ nUserid: OTHER, cNote: 'n' } as any, 'I', undefined);
    expect(res.msg).toBe(-1);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('insert is 403, and nothing is written, when the caller cannot see the session', async () => {
    const { svc, db } = build({ success: true, data: [] });
    await expect(svc.insertHighlights({ nMasterid: ME, nCaseid: CASE, nSessionid: SES, cNote: 'n' } as any, 'I', { userId: ME, isAdmin: false }))
      .rejects.toBeInstanceOf(ForbiddenException);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('delete of someone else\'s mark is 403 and nothing is deleted', async () => {
    const { svc, db } = build({ success: true, data: [{ nUserid: OTHER }] });
    await expect(svc.deleteHighlights({ nHid: HID, nMasterid: ME }, 'D')).rejects.toBeInstanceOf(ForbiddenException);
    expect(db.rowQuery).toHaveBeenCalledWith(expect.stringContaining('"RHighlights"'), [HID]);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('delete of my own mark goes through', async () => {
    const { svc, db } = build({ success: true, data: [{ nUserid: ME.toUpperCase() }] });
    await svc.deleteHighlights({ nHid: HID, nMasterid: ME }, 'D');
    expect(db.executeRef).toHaveBeenCalledWith('qmark_handler', expect.objectContaining({ nHid: HID, permission: 'D' }), 'realtime');
  });

  it('a global admin may delete any mark', async () => {
    const { svc, db } = build({ success: true, data: [{ nUserid: OTHER }] }, true);
    await svc.deleteHighlights({ nHid: HID, nMasterid: ME }, 'D', true);
    expect(db.executeRef).toHaveBeenCalled();
  });

  it('a failed owner lookup does not delete', async () => {
    const { svc, db } = build({ success: false, error: 'x' });
    const res = await svc.deleteHighlights({ nHid: HID, nMasterid: ME }, 'D');
    expect(res.msg).toBe(-1);
    expect(db.executeRef).not.toHaveBeenCalled();
  });
});
