import { ROLES_BUSY_VALUE, isDeadlock, isRolesBusy, rolesBusy } from './roles-busy';

/*
 * Migration D (fix round 1): while a global role change holds the global roles key for more than about 2 s, the case
 * and global functions answer { msg -1, value 'Roles are being updated, try again' }, and et_case_seed_default_roles
 * (which B's et_pm_update_modules calls first) raises that same message with SQLSTATE 55P03 (lock_not_available).
 * DbService.query keeps only the message of a thrown error (a string); a call inside a save transaction keeps the
 * error object (with its SQLSTATE in `code`).
 */
describe('roles busy (the "try again" answer of migration D)', () => {
  it('is { msg -1, value "Roles are being updated, try again" }, a fresh object each time', () => {
    expect(ROLES_BUSY_VALUE).toBe('Roles are being updated, try again');
    const first = rolesBusy();
    expect(first).toEqual({ msg: -1, value: 'Roles are being updated, try again' });
    first.value = 'changed';
    expect(rolesBusy()).toEqual({ msg: -1, value: 'Roles are being updated, try again' });
  });

  it.each([
    ['the message DbService.query keeps of the 55P03 the seed raises', 'Roles are being updated, try again'],
    ['an error object with SQLSTATE 55P03 (a call inside a save transaction)', { code: '55P03', message: 'could not obtain lock on row in relation "RoleMaster"' }],
    ['an Error whose message is the seed text', new Error('Roles are being updated, try again')],
  ])('recognises %s', (_label, error) => {
    expect(isRolesBusy(error)).toBe(true);
  });

  it.each([
    ['another database message', 'relation "GlobalRole" does not exist'],
    ['a lock timeout text (its SQLSTATE is lost in DbService.query; it stays a plain failure)', 'canceling statement due to lock timeout'],
    ['the seed text inside a longer text', 'ERROR: Roles are being updated, try again (extra)'],
    ['another SQLSTATE', { code: '23505', message: 'duplicate key value violates unique constraint' }],
    ['nothing', undefined],
    ['null', null],
    ['an empty object', {}],
    ['a number', 55],
  ])('does not take %s for busy', (_label, error) => {
    expect(isRolesBusy(error)).toBe(false);
  });

  it('does not take a deadlock for busy (only the routes that can meet E1 map it)', () => {
    expect(isRolesBusy('deadlock detected')).toBe(false);
    expect(isRolesBusy({ code: '40P01', message: 'deadlock detected' })).toBe(false);
  });
});

/*
 * Migration E review E1: et_global_userrole_set (TeamRelation, then UserPermission) and B's et_user_team_management
 * (UserPermission, then TeamRelation) can deadlock on the same person in the same case; PostgreSQL aborts one side with
 * SQLSTATE 40P01, primary message 'deadlock detected'. Nothing is written by the aborted side.
 */
describe('deadlock (SQLSTATE 40P01)', () => {
  it.each([
    ['the message DbService.query keeps', 'deadlock detected'],
    ['an error object with SQLSTATE 40P01', { code: '40P01', message: 'deadlock detected', detail: 'Process 1 waits for ShareLock on transaction 2' }],
    ['an Error whose message is the deadlock text', new Error('deadlock detected')],
  ])('recognises %s', (_label, error) => {
    expect(isDeadlock(error)).toBe(true);
  });

  it.each([
    ['the busy text', 'Roles are being updated, try again'],
    ['a 55P03 object', { code: '55P03', message: 'Roles are being updated, try again' }],
    ['the deadlock text inside a longer text', 'ERROR: deadlock detected'],
    ['another database message', 'could not serialize access due to concurrent update'],
    ['nothing', undefined],
    ['null', null],
    ['an empty object', {}],
  ])('does not take %s for a deadlock', (_label, error) => {
    expect(isDeadlock(error)).toBe(false);
  });
});
