import { CASE_ACCESS_ASSIGNED_ONLY_KEY, requestIsAssignedOnly } from '@app/permissions';
import { CASE_ACCESS_ASSIGNED_ONLY, caseAccessAssignedOnly } from './case-access.interceptor';

// Task 31 fix round 2 (out of scope 4): the box-safe copy of the assigned-only request key in @app/permissions must be
// the key the interceptor sets, and both readers must agree.
describe('the assigned-only request key', () => {
  it('is one key in both libs', () => {
    expect(CASE_ACCESS_ASSIGNED_ONLY_KEY).toBe(CASE_ACCESS_ASSIGNED_ONLY);
    for (const req of [{ [CASE_ACCESS_ASSIGNED_ONLY]: true }, { [CASE_ACCESS_ASSIGNED_ONLY]: false }, {}, null]) {
      expect(requestIsAssignedOnly(req)).toBe(caseAccessAssignedOnly(req));
    }
  });
});
