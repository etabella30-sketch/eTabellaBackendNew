/**
 * Per-case module permissions (roles per case, Phase 2): the rule the servers apply to a module code (PermissionModule
 * cType, e.g. 'ED' Export / Download) for a user in a case. The row is what et_pm_get_user_permission answers:
 *  - jPermission: the cType of every module the user is DENIED in the case; null for a super admin (and when nothing
 *    is denied);
 *  - jEnforced: the cType of every module whose release switch ("PermissionEnforce") is on; '[]' when none.
 * A module is blocked only when it is denied AND switched on, so with the switch off every route behaves as before.
 *
 * Pure (R2, permissions.purity.spec.ts): the row is read through the ModulePermissionReader port a host binds (the
 * apps use @app/global/utility/module-permission, which calls the procedure through DbService).
 */

/** One et_pm_get_user_permission row, as far as the rule needs it. */
export interface ModulePermissionRow {
  jPermission: unknown;
  jEnforced?: unknown;
}

/** Port: the user's module permission row in a case; null when there is none. Throws when it cannot be read. */
export interface ModulePermissionReader {
  read(nMasterid: string, nCaseid: string): Promise<ModulePermissionRow | null>;
}

function codes(value: unknown): readonly string[] {
  return Array.isArray(value) ? value.filter((v): v is string => typeof v === 'string') : [];
}

/** True when `code` is denied to the user in the case AND its switch is on. No row / super admin = not blocked. */
export function isModuleBlocked(row: ModulePermissionRow | null | undefined, code: string): boolean {
  if (!row || row.jPermission === null || row.jPermission === undefined) return false;
  return codes(row.jPermission).includes(code) && codes(row.jEnforced).includes(code);
}
