import { BadRequestException, ForbiddenException, InternalServerErrorException } from '@nestjs/common';
import { CASE_OBJECTS_CASE_ADMIN_SQL } from '@app/permissions';
import {
  ADMIN, CASE_A, CASE_ADMIN, CASE_ADMIN_B, caseObjectWorld, ENDED, ENDED_CASE_ADMIN, INACTIVE, INACTIVE_CASE_ADMIN, MEMBER, STRANGER,
} from '../testing/case-object-world';
import { assertCaseAdminOfCaseObject, CASE_OBJECT_CHECK_FAILED } from './case-object-change-gate';

const P_A = 'd0000000-0000-4000-8000-00000000000a';
const P_NONE = 'd0000000-0000-4000-8000-00000000000e';
const TEXT = { required: 'A job id is required', refused: 'Only a case admin can stop this job' };

describe('assertCaseAdminOfCaseObject (Task 21: a Case Admin / platform admin action on one object of a case)', () => {
  const saved = process.env.CASE_ACCESS_ENFORCE;
  let world: ReturnType<typeof caseObjectWorld>;
  const check = (userId: unknown, id: unknown) =>
    assertCaseAdminOfCaseObject(world.gate, { rowQuery: world.rowQuery }, 'paginationTask', userId, id, TEXT);

  beforeEach(() => {
    world = caseObjectWorld({ paginationTask: { [P_A]: CASE_A, [P_NONE]: null } });
    process.env.CASE_ACCESS_ENFORCE = 'true';
    jest.spyOn(console, 'error').mockImplementation(() => undefined);
  });
  afterEach(() => {
    if (saved === undefined) delete process.env.CASE_ACCESS_ENFORCE; else process.env.CASE_ACCESS_ENFORCE = saved;
    jest.restoreAllMocks();
  });

  it('answers the case for an active Case Admin of it, after the access-limit check, one look-up of the Case Admin SQL', async () => {
    await expect(check(CASE_ADMIN, P_A.toUpperCase())).resolves.toBe(CASE_A);
    expect(world.rowQuery.mock.calls).toEqual([[CASE_OBJECTS_CASE_ADMIN_SQL.paginationTask, [CASE_ADMIN, [P_A]]]]);
    expect(world.gate.check).toHaveBeenCalledWith({ userId: CASE_ADMIN, isAdmin: false }, [{ nCaseid: CASE_A }]);
  });

  it('403 for an ordinary active member of the case, and the access limit is not asked', async () => {
    await expect(check(MEMBER, P_A)).rejects.toEqual(new ForbiddenException({ msg: -1, value: TEXT.refused }));
    expect(world.gate.check).not.toHaveBeenCalled();
  });

  it('403 for a Case Admin of another case, an inactive Case Admin row, a stranger, an inactive member, an unknown job, no case', async () => {
    const refused = new ForbiddenException({ msg: -1, value: TEXT.refused });
    for (const [user, id] of [
      [CASE_ADMIN_B, P_A], [INACTIVE_CASE_ADMIN, P_A], [STRANGER, P_A], [INACTIVE, P_A],
      [CASE_ADMIN, 'd0000000-0000-4000-8000-0000000000ff'], [CASE_ADMIN, P_NONE], [undefined, P_A], ['', P_A],
    ]) {
      await expect(check(user, id)).rejects.toEqual(refused);
    }
    expect(world.gate.check).not.toHaveBeenCalled();
  });

  it('an ended Case Admin gets the access-limit 403 while it is switched on, and an ended plain member is refused first', async () => {
    await expect(check(ENDED_CASE_ADMIN, P_A)).rejects.toMatchObject({ response: { cCode: 'case_access_ended', nCaseid: CASE_A } });
    await expect(check(ENDED, P_A)).rejects.toEqual(new ForbiddenException({ msg: -1, value: TEXT.refused }));
  });

  it('a platform admin passes for any job, the access limit not asked', async () => {
    await expect(check(ADMIN, P_A)).resolves.toBe(CASE_A);
    await expect(check(ADMIN, P_NONE)).resolves.toBeNull();
    expect(world.gate.check).not.toHaveBeenCalled();
  });

  it('400 for a missing, malformed or nil id, before any look-up', async () => {
    for (const id of [undefined, null, '', 'x', '00000000-0000-0000-0000-000000000000', [P_A]]) {
      await expect(check(CASE_ADMIN, id)).rejects.toEqual(new BadRequestException({ msg: -1, value: TEXT.required }));
    }
    expect(world.rowQuery).not.toHaveBeenCalled();
  });

  it('500 with the fixed text when the look-up fails; the error text stays in the log', async () => {
    world.failNext();
    await expect(check(CASE_ADMIN, P_A)).rejects.toEqual(new InternalServerErrorException({ msg: -1, value: CASE_OBJECT_CHECK_FAILED }));
    expect(world.gate.check).not.toHaveBeenCalled();
  });
});
