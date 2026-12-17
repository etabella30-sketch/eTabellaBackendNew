import { readFileSync } from 'fs';
import * as path from 'path';
import { CASE_ADMIN_ROLE_ID as MIDDLEWARE_CASE_ADMIN_ROLE_ID } from '@app/global/middleware/case.admin.middleware';
import { CASE_ADMIN_ROLE_ID } from '@app/permissions';

/*
 * 2026-12-10 review fix 6 (case role flow): et_case_role_allowed in
 * assets/sql-migrations/2026-12-10_case_role_catalogue.up.sql types the Case Admin role id as a literal (SQL cannot
 * import the TypeScript constant). This spec pins that literal to CASE_ADMIN_ROLE_ID (@app/permissions), the constant
 * PermissionService and isCaseAdmin / CaseAdminMiddleware use for the same rule, so one cannot change without the
 * other. It reads the file only: no database.
 */
const ROOT = path.resolve(__dirname, '../../../../../..');
const MIGRATION = path.join(ROOT, 'assets', 'sql-migrations', '2026-12-10_case_role_catalogue.up.sql');
const UUID_LITERAL = /'([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})'/gi;

/** The body (between the $fn$ quotes) of the one CREATE OR REPLACE FUNCTION public.<name>( in the script. */
function functionBody(sql: string, name: string): string {
  const head = new RegExp(`CREATE\\s+OR\\s+REPLACE\\s+FUNCTION\\s+public\\.${name}\\s*\\(`, 'gi');
  const starts = [...sql.matchAll(head)];
  if (starts.length !== 1) throw new Error(`expected one definition of ${name}, found ${starts.length}`);
  const open = sql.indexOf('$fn$', starts[0].index ?? 0);
  const close = open < 0 ? -1 : sql.indexOf('$fn$', open + 4);
  if (open < 0 || close < 0) throw new Error(`no $fn$ body for ${name}`);
  return sql.slice(open + 4, close);
}

describe('et_case_role_allowed and CASE_ADMIN_ROLE_ID', () => {
  const body = (): string => functionBody(readFileSync(MIGRATION, 'utf8'), 'et_case_role_allowed');

  it('the service and the middleware use one constant', () => {
    expect(MIDDLEWARE_CASE_ADMIN_ROLE_ID).toBe(CASE_ADMIN_ROLE_ID);
  });

  it('the function names exactly one role id, and it is CASE_ADMIN_ROLE_ID', () => {
    const ids = [...body().matchAll(UUID_LITERAL)].map((m) => m[1].toLowerCase());
    expect(ids).toEqual([CASE_ADMIN_ROLE_ID]);
  });

  it('that id is the role of the ACTIVE TeamRelation row of the case it checks, as isCaseAdmin does', () => {
    const b = body();
    expect(b).toMatch(/FROM public\."TeamRelation" t/);
    expect(b).toMatch(new RegExp(`t\\."nRoleid" = '${CASE_ADMIN_ROLE_ID}'::uuid AND t\\."cStatus" = 'A'`));
  });
});
