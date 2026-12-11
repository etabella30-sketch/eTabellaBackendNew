import { BadRequestException, ForbiddenException, InternalServerErrorException } from '@nestjs/common';
import { CASE_OBJECTS_ACCESS_SQL } from '@app/permissions';
import { ADMIN, CASE_A, caseObjectWorld, ENDED, INACTIVE, MEMBER, STRANGER } from '../testing/case-object-world';
import { assertCanChangeCaseObject, CASE_OBJECT_CHECK_FAILED } from './case-object-change-gate';

const P_A = 'd0000000-0000-4000-8000-00000000000a';
const P_NONE = 'd0000000-0000-4000-8000-00000000000e';
const TEXT = { required: 'A job id is required', refused: 'You are not permitted to stop this job' };

describe('assertCanChangeCaseObject (JWT apps\' change gate for one object of a case)', () => {
  const saved = process.env.CASE_ACCESS_ENFORCE;
  let world: ReturnType<typeof caseObjectWorld>;
  const check = (userId: unknown, id: unknown) =>
    assertCanChangeCaseObject(world.gate, { rowQuery: world.rowQuery }, 'paginationTask', userId, id, TEXT);

  beforeEach(() => {
    world = caseObjectWorld({ paginationTask: { [P_A]: CASE_A, [P_NONE]: null } });
    process.env.CASE_ACCESS_ENFORCE = 'true';
    jest.spyOn(console, 'error').mockImplementation(() => undefined);
  });
  afterEach(() => {
    if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    jest.restoreAllMocks();
  });

  it('answers the case for an active member after the access-limit check, one look-up of the kind\'s SQL', async () => {
    await expect(check(MEMBER, P_A.toUpperCase())).resolves.toBe(CASE_A);
    expect(world.rowQuery.mock.calls).toEqual([[CASE_OBJECTS_ACCESS_SQL.paginationTask, [MEMBER, [P_A]]]]);
    expect(world.gate.check).toHaveBeenCalledWith({ userId: MEMBER, isAdmin: false }, [{ nCaseid: CASE_A }]);
  });

  it('400 for a missing, malformed or nil id, before any look-up', async () => {
    for (const id of [undefined, null, '', 'x', '00000000-0000-0000-0000-000000000000', [P_A]]) {
      await expect(check(MEMBER, id)).rejects.toEqual(new BadRequestException({ msg: -1, value: TEXT.required }));
    }
    expect(world.rowQuery).not.toHaveBeenCalled();
  });

  it('403 for a caller that is not a user id, a non-member, an inactive row, an unknown job or one with no case', async () => {
    const refused = new ForbiddenException({ msg: -1, value: TEXT.refused });
    await expect(check(undefined, P_A)).rejects.toEqual(refused);
    await expect(check('', P_A)).rejects.toEqual(refused);
    await expect(check(STRANGER, P_A)).rejects.toEqual(refused);
    await expect(check(INACTIVE, P_A)).rejects.toEqual(refused);
    await expect(check(MEMBER, 'd0000000-0000-4000-8000-0000000000ff')).rejects.toEqual(refused);
    await expect(check(MEMBER, P_NONE)).rejects.toEqual(refused);
    expect(world.gate.check).not.toHaveBeenCalled();
  });

  it('an ended member gets the access-limit 403 while it is switched on, and passes while it is off', async () => {
    await expect(check(ENDED, P_A)).rejects.toMatchObject({ status: 403, response: { cCode: 'case_access_ended', nCaseid: CASE_A } });
    delete process.env.CASE_ACCESS_ENFORCE;
    await expect(check(ENDED, P_A)).resolves.toBe(CASE_A);
  });

  it('a platform admin passes for any job, the access limit not asked', async () => {
    await expect(check(ADMIN, P_A)).resolves.toBe(CASE_A);
    await expect(check(ADMIN, P_NONE)).resolves.toBeNull();
    expect(world.gate.check).not.toHaveBeenCalled();
  });

  it('500 with the fixed text when the look-up throws or answers no rows array; the error text stays in the log', async () => {
    world.failNext();
    await expect(check(MEMBER, P_A)).rejects.toEqual(new InternalServerErrorException({ msg: -1, value: CASE_OBJECT_CHECK_FAILED }));
    const db = { rowQuery: jest.fn(async () => ({ success: false, error: { message: 'relation "x" does not exist' } })) };
    await expect(assertCanChangeCaseObject(world.gate, db, 'paginationTask', MEMBER, P_A, TEXT))
      .rejects.toEqual(new InternalServerErrorException({ msg: -1, value: CASE_OBJECT_CHECK_FAILED }));
    const odd = { rowQuery: jest.fn(async () => ({ success: true, data: null })) };
    await expect(assertCanChangeCaseObject(world.gate, odd, 'paginationTask', MEMBER, P_A, TEXT)).rejects.toBeInstanceOf(InternalServerErrorException);
  });
});
