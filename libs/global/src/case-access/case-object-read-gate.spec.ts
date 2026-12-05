import { ForbiddenException, InternalServerErrorException } from '@nestjs/common';
import { CASE_OBJECTS_ACCESS_SQL } from '@app/permissions';
import { ADMIN, CASE_A, CASE_B, caseObjectWorld, ENDED, INACTIVE, MEMBER, STRANGER } from '../testing/case-object-world';
import { assertCanReadCaseObjects, CASE_OBJECT_CHECK_FAILED } from './case-object-change-gate';

/*
 * Task 20: the read gate of the JWT-app routes that name case objects by their own ids (tabinfo, file_metadata,
 * getfiledata, sharedusers, ocrdata, getcontactdetail, getweblinklist, getbatchlogdetail). Same rule as the change
 * gate: platform admin, or active member of every object's case; then the access limit. All or nothing.
 */

const D_A1 = 'd0000000-0000-4000-8000-0000000000a1';
const D_A2 = 'd0000000-0000-4000-8000-0000000000a2';
const D_B = 'd0000000-0000-4000-8000-0000000000b1';
const D_NONE = 'd0000000-0000-4000-8000-0000000000e1';
const F_A = 'f0000000-0000-4000-8000-0000000000a1';
const F_B = 'f0000000-0000-4000-8000-0000000000b1';
const REFUSED = 'You are not permitted to read these documents';

describe('assertCanReadCaseObjects (JWT apps\' read gate for objects named by id)', () => {
  const saved = process.env.CASE_ACCESS_ENFORCE;
  let world: ReturnType<typeof caseObjectWorld>;
  const read = (userId: unknown, objects: Array<{ kind: any; ids: string[] }>) =>
    assertCanReadCaseObjects(world.gate, { rowQuery: world.rowQuery }, userId, objects, REFUSED);
  const refused = new ForbiddenException({ msg: -1, value: REFUSED });

  beforeEach(() => {
    world = caseObjectWorld({
      document: { [D_A1]: CASE_A, [D_A2]: CASE_A, [D_B]: CASE_B, [D_NONE]: null },
      folder: { [F_A]: CASE_A, [F_B]: CASE_B },
    });
    process.env.CASE_ACCESS_ENFORCE = 'true';
    jest.spyOn(console, 'error').mockImplementation(() => undefined);
  });
  afterEach(() => {
    if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    jest.restoreAllMocks();
  });

  it('passes an active member of every object\'s case: one look-up per kind, then the access limit on the cases', async () => {
    await expect(read(MEMBER, [{ kind: 'document', ids: [D_A1, D_A2] }, { kind: 'folder', ids: [F_A] }])).resolves.toEqual([CASE_A]);
    expect(world.rowQuery.mock.calls).toEqual([
      [CASE_OBJECTS_ACCESS_SQL.document, [MEMBER, [D_A1, D_A2]]],
      [CASE_OBJECTS_ACCESS_SQL.folder, [MEMBER, [F_A]]],
    ]);
    expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
  });

  it('one foreign, unknown or caseless id refuses the whole request, whatever kind it is', async () => {
    for (const objects of [
      [{ kind: 'document', ids: [D_A1, D_B] }],
      [{ kind: 'document', ids: [D_A1] }, { kind: 'folder', ids: [F_B] }],
      [{ kind: 'document', ids: [D_A1, 'd0000000-0000-4000-8000-0000000000ff'] }],
      [{ kind: 'document', ids: [D_NONE] }],
    ]) {
      await expect(read(MEMBER, objects)).rejects.toEqual(refused);
    }
    expect(world.gate.check).not.toHaveBeenCalled();
  });

  it('refuses a non-member, an inactive team row and a caller that is not a user id', async () => {
    await expect(read(STRANGER, [{ kind: 'document', ids: [D_A1] }])).rejects.toEqual(refused);
    await expect(read(INACTIVE, [{ kind: 'document', ids: [D_A1] }])).rejects.toEqual(refused);
    for (const who of [undefined, '', 'x']) await expect(read(who, [{ kind: 'document', ids: [D_A1] }])).rejects.toEqual(refused);
  });

  it('a request naming nothing is refused (the hosts answer that themselves before asking)', async () => {
    await expect(read(MEMBER, [])).rejects.toEqual(refused);
    await expect(read(MEMBER, [{ kind: 'document', ids: [] }])).rejects.toEqual(refused);
    expect(world.rowQuery).not.toHaveBeenCalled();
  });

  it('an ended member gets the access-limit 403 while it is on', async () => {
    await expect(read(ENDED, [{ kind: 'document', ids: [D_A1] }])).rejects.toMatchObject({ status: 403, response: { cCode: 'case_access_ended', nCaseid: CASE_A } });
  });

  it('a platform admin reads any object, caseless ones included, the access limit not asked', async () => {
    await expect(read(ADMIN, [{ kind: 'document', ids: [D_A1, D_B, D_NONE] }])).resolves.toEqual([CASE_A, CASE_B]);
    expect(world.gate.check).not.toHaveBeenCalled();
  });

  it('500 with the fixed text when a look-up fails; the database text stays in the log', async () => {
    world.failNext();
    await expect(read(MEMBER, [{ kind: 'document', ids: [D_A1] }]))
      .rejects.toEqual(new InternalServerErrorException({ msg: -1, value: CASE_OBJECT_CHECK_FAILED }));
    const odd = { rowQuery: jest.fn(async () => ({ success: true, data: null })) };
    await expect(assertCanReadCaseObjects(world.gate, odd, MEMBER, [{ kind: 'document', ids: [D_A1] }], REFUSED))
      .rejects.toBeInstanceOf(InternalServerErrorException);
  });
});
