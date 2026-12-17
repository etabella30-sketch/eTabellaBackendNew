import { isModuleBlocked } from './module-permission';

// The rule the server applies to a module (cType) in a case: blocked only when the user is denied it there
// (jPermission) AND its release switch is on (jEnforced). Same rule as the screens (parent spec 8.6).
describe('isModuleBlocked', () => {
  it('blocks a denied module whose switch is on', () => {
    expect(isModuleBlocked({ jPermission: ['ED', 'PT'], jEnforced: ['ED'] }, 'ED')).toBe(true);
  });

  it('does not block a denied module whose switch is off', () => {
    expect(isModuleBlocked({ jPermission: ['ED'], jEnforced: [] }, 'ED')).toBe(false);
    expect(isModuleBlocked({ jPermission: ['ED'], jEnforced: ['PT'] }, 'ED')).toBe(false);
  });

  it('does not block a module that is switched on but not denied', () => {
    expect(isModuleBlocked({ jPermission: ['PT'], jEnforced: ['ED', 'PT'] }, 'ED')).toBe(false);
    expect(isModuleBlocked({ jPermission: [], jEnforced: ['ED'] }, 'ED')).toBe(false);
  });

  it('never blocks a super admin (jPermission null) or a missing row', () => {
    expect(isModuleBlocked({ jPermission: null, jEnforced: ['ED'] }, 'ED')).toBe(false);
    expect(isModuleBlocked(null, 'ED')).toBe(false);
    expect(isModuleBlocked(undefined, 'ED')).toBe(false);
  });

  it('treats a missing jEnforced (a database without the switch) as every switch off', () => {
    expect(isModuleBlocked({ jPermission: ['ED'] } as any, 'ED')).toBe(false);
    expect(isModuleBlocked({ jPermission: ['ED'], jEnforced: null }, 'ED')).toBe(false);
  });

  it('matches the code exactly and ignores values that are not arrays of strings', () => {
    expect(isModuleBlocked({ jPermission: ['ed'], jEnforced: ['ed'] }, 'ED')).toBe(false);
    expect(isModuleBlocked({ jPermission: 'ED', jEnforced: 'ED' }, 'ED')).toBe(false);
    expect(isModuleBlocked({ jPermission: [{ ED: 1 }], jEnforced: ['ED'] }, 'ED')).toBe(false);
  });
});
