import { ForbiddenException, InternalServerErrorException } from '@nestjs/common';
import { CASE_OBJECTS_ACCESS_SQL } from '@app/permissions';
import { ADMIN, CASE_A, CASE_B, caseObjectWorld, ENDED, INACTIVE, MEMBER, STRANGER } from '../testing/case-object-world';
import { assertCanReadCaseObjects, assertCaseObjectsWithinLimit, CASE_OBJECT_CHECK_FAILED, readableCaseObjectIds } from './case-object-change-gate';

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

/*
 * Task 20 fix round 1 (review I1): the filter form of the read gate, for coreapi doclink/docdetail, which drops what
 * the caller may not read instead of refusing. Same rule per id: platform admin, or active member of the id's case;
 * then the access limit on the cases kept.
 */
describe('readableCaseObjectIds (the read gate as a filter)', () => {
  const saved = process.env.CASE_ACCESS_ENFORCE;
  let world: ReturnType<typeof caseObjectWorld>;
  const readable = (userId: unknown, ids: string[]) => readableCaseObjectIds(world.gate, { rowQuery: world.rowQuery }, 'document', userId, ids);

  beforeEach(() => {
    world = caseObjectWorld({ document: { [D_A1]: CASE_A, [D_A2]: CASE_A, [D_B]: CASE_B, [D_NONE]: null } });
    process.env.CASE_ACCESS_ENFORCE = 'true';
    jest.spyOn(console, 'error').mockImplementation(() => undefined);
  });
  afterEach(() => {
    if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    jest.restoreAllMocks();
  });

  it('keeps the ids of cases the caller is an active member of, in the order asked (lower case, no duplicates); one look-up, then the limit on those cases', async () => {
    const unknown = 'd0000000-0000-4000-8000-0000000000ff';
    await expect(readable(MEMBER, [D_B, D_A2.toUpperCase(), D_NONE, unknown, D_A1, D_A2])).resolves.toEqual([D_A2, D_A1]);
    expect(world.rowQuery.mock.calls).toEqual([[CASE_OBJECTS_ACCESS_SQL.document, [MEMBER, [D_B, D_A2, D_NONE, unknown, D_A1]]]]);
    expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
  });

  it('keeps nothing for a caller with no team row on the case, or an inactive one; the limit is not asked', async () => {
    await expect(readable(STRANGER, [D_A1])).resolves.toEqual([]);
    await expect(readable(INACTIVE, [D_A1, D_A2])).resolves.toEqual([]);
    expect(world.gate.check).not.toHaveBeenCalled();
  });

  it('a platform admin keeps every id, caseless ones included, the access limit not asked', async () => {
    await expect(readable(ADMIN, [D_A1, D_B, D_NONE])).resolves.toEqual([D_A1, D_B, D_NONE]);
    expect(world.gate.check).not.toHaveBeenCalled();
  });

  it('an ended member gets the access-limit 403 while it is on; with the switch off the ids are kept', async () => {
    await expect(readable(ENDED, [D_A1])).rejects.toMatchObject({ status: 403, response: { cCode: 'case_access_ended', nCaseid: CASE_A } });
    delete process.env.CASE_ACCESS_ENFORCE;
    await expect(readable(ENDED, [D_A1])).resolves.toEqual([D_A1]);
  });

  it('no look-up for a caller that is not a user id or for no id that could match', async () => {
    for (const [who, ids] of [[undefined, [D_A1]], ['x', [D_A1]], [MEMBER, []], [MEMBER, ['x', '']]] as const) {
      await expect(readable(who, [...ids])).resolves.toEqual([]);
    }
    expect(world.rowQuery).not.toHaveBeenCalled();
  });

  it('500 with the fixed text when the look-up fails', async () => {
    world.failNext();
    await expect(readable(MEMBER, [D_A1])).rejects.toEqual(new InternalServerErrorException({ msg: -1, value: CASE_OBJECT_CHECK_FAILED }));
  });
});

/*
 * The access limit alone, for a read whose own rule already allowed the caller. Membership is not asked: only an
 * ended caller of the object's case is refused (while the limit is on). Since Task 20 fix round 1 (review I1) no route
 * calls it: navigation/sharedusers 'D' and 'F', its only callers, now run assertCanReadCaseObjects (the route's spec,
 * navigation.sharedusers.access.spec.ts, pins that a recipient on no team or on an inactive row is refused there).
 */
describe('assertCaseObjectsWithinLimit (the access limit for an object a neighbour rule allowed; no route calls it)', () => {
  const saved = process.env.CASE_ACCESS_ENFORCE;
  let world: ReturnType<typeof caseObjectWorld>;
  const limit = (userId: string, ids: string[]) => assertCaseObjectsWithinLimit(world.gate, { rowQuery: world.rowQuery }, 'document', userId, ids);

  beforeEach(() => {
    world = caseObjectWorld({ document: { [D_A1]: CASE_A, [D_B]: CASE_B, [D_NONE]: null } });
    process.env.CASE_ACCESS_ENFORCE = 'true';
    jest.spyOn(console, 'error').mockImplementation(() => undefined);
  });
  afterEach(() => {
    if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    jest.restoreAllMocks();
  });

  it('asks the limit for the object\'s case only: membership is NOT asked (a caller on no team passes, which is why it is never a read\'s only check)', async () => {
    await expect(limit(STRANGER, [D_A1])).resolves.toEqual([CASE_A]);
    expect(world.rowQuery.mock.calls).toEqual([[CASE_OBJECTS_ACCESS_SQL.document, [STRANGER, [D_A1]]]]);
    expect(world.gate.check).toHaveBeenCalledWith({ userId: STRANGER, isAdmin: false }, [{ nCaseid: CASE_A }]);
  });

  it('refuses an ended caller with the access-limit 403', async () => {
    await expect(limit(ENDED, [D_A1])).rejects.toMatchObject({ status: 403, response: { cCode: 'case_access_ended', nCaseid: CASE_A } });
  });

  it('an object with no case (or unknown) adds no case; a platform admin is not asked', async () => {
    await expect(limit(MEMBER, [D_NONE])).resolves.toEqual([]);
    await expect(limit(ADMIN, [D_B])).resolves.toEqual([CASE_B]);
    expect(world.gate.check).not.toHaveBeenCalledWith(expect.objectContaining({ userId: ADMIN }), expect.anything());
  });

  it('500 with the fixed text when the look-up fails', async () => {
    world.failNext();
    await expect(limit(MEMBER, [D_A1])).rejects.toEqual(new InternalServerErrorException({ msg: -1, value: CASE_OBJECT_CHECK_FAILED }));
  });
});
