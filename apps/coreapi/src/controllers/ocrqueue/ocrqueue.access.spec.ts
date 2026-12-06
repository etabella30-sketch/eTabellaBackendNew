import 'reflect-metadata';
import { caseAccessSessionRouteOf } from '@app/permissions';
import { OcrqueueController } from './ocrqueue.controller';
import { OCR_MEMBER_SCOPE_SQL, OcrqueueService } from '../../services/ocrqueue/ocrqueue.service';

/**
 * Task 31 fix round 1 (review C1): et_ocr_list ignores nCaseid and lists every case with a pending OCR row, and its
 * uploaders. A platform admin keeps every row; anyone else gets only the cases where they hold an ACTIVE team row (and
 * the uploaders of those cases). get_ocrfilelist is member-only (the gate's no_access; no assignment exception).
 */
const ME = '11111111-1111-4111-8111-111111111111';
const MINE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const OTHER = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const U_MINE = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const U_OTHER = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';

const SP_ROWS = [
  [{ nCaseid: MINE, cCasename: 'mine', cCaseno: '1' }, { nCaseid: OTHER, cCasename: 'secret', cCaseno: '2' }],
  [{ nUserid: U_MINE, cFname: 'a' }, { nUserid: U_OTHER, cFname: 'b' }],
];

function build(scope: { aCases: string[]; aUsers: string[] } | 'fail' = { aCases: [MINE], aUsers: [U_MINE] }) {
  const db = {
    executeRef: jest.fn().mockResolvedValue({ success: true, data: JSON.parse(JSON.stringify(SP_ROWS)) }),
    rowQuery: jest.fn(async (text: string) => {
      if (text !== OCR_MEMBER_SCOPE_SQL) throw new Error(`unexpected query ${text}`);
      return scope === 'fail' ? { success: false, error: 'x' } : { success: true, data: [scope] };
    }),
  };
  const service = new OcrqueueService(db as any);
  const ctrl = new OcrqueueController(service);
  return { db, ctrl };
}

describe('ocrqueue access (Task 31 fix round 1, review C1)', () => {
  it('get_ocrlist, a non-admin with no query: only the cases where they hold an active team row, and their uploaders', async () => {
    const { db, ctrl } = build();
    const res = await ctrl.getOcrdata({ nMasterid: ME } as any, false);
    expect(res).toEqual([[SP_ROWS[0][0]], [SP_ROWS[1][0]]]);
    expect(db.rowQuery).toHaveBeenCalledWith(OCR_MEMBER_SCOPE_SQL, [ME]);
  });

  it('get_ocrlist, a non-admin on no case: nothing', async () => {
    const { ctrl } = build({ aCases: [], aUsers: [] });
    expect(await ctrl.getOcrdata({ nMasterid: ME } as any, false)).toEqual([[], []]);
  });

  it('get_ocrlist, the scope query fails or no caller id: nothing (fail closed)', async () => {
    expect(await build('fail').ctrl.getOcrdata({ nMasterid: ME } as any, false)).toEqual([[], []]);
    const { db, ctrl } = build();
    expect(await ctrl.getOcrdata({} as any, false)).toEqual([[], []]);
    expect(db.rowQuery).not.toHaveBeenCalled();
  });

  it('get_ocrlist, a platform admin: every row as today, no scope query', async () => {
    const { db, ctrl } = build();
    expect(await ctrl.getOcrdata({ nMasterid: ME } as any, true)).toEqual(SP_ROWS);
    expect(db.rowQuery).not.toHaveBeenCalled();
  });

  it('neither route carries the assignment exception any more (member-only at the gate)', () => {
    expect(caseAccessSessionRouteOf(OcrqueueController.prototype.getOcrdata)).toBeNull();
    expect(caseAccessSessionRouteOf(OcrqueueController.prototype.getOcrFiledata)).toBeNull();
  });

  it('get_ocrfilelist for a member: the SP answer unchanged', async () => {
    const { ctrl, db } = build();
    db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ id: 'x' }]] });
    expect(await ctrl.getOcrFiledata({ nCaseid: MINE, nMasterid: ME } as any)).toEqual([{ id: 'x' }]);
  });
});
