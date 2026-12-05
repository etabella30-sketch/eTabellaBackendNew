import * as fs from 'fs';
import * as path from 'path';

/*
 * Task 27 R2: "a super admin is never ended" is enforced in ONE place, public.et_case_access_ended (made so by
 * assets/sql-migrations/2026-12-06d_access_limit_super_admin_never_ended.up.sql). That is only true while every ended
 * test in the apps calls the function instead of comparing "dAccessEnd" with the clock itself. This guard:
 *   1. fails when production TypeScript (apps/<app>/src, libs/<lib>/src, not specs or test helpers) compares
 *      "dAccessEnd" in SQL;
 *   2. pins the files whose SQL calls the function (the Task 27 report, A.2), so a new one is added knowingly;
 *   3. checks that the newest migration defining the function keeps the super-admin exclusion.
 */
const ROOT = path.resolve(__dirname, '..', '..', '..');
const MIGRATIONS = path.join(ROOT, 'assets', 'sql-migrations');

function sources(): string[] {
  const out: string[] = [];
  const walk = (dir: string): void => {
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
      if (e.name === 'node_modules' || e.name === 'testing') continue;
      const p = path.join(dir, e.name);
      if (e.isDirectory()) walk(p);
      else if (e.name.endsWith('.ts') && !/\.spec\.ts$|spec-[\w-]*\.ts$|[\w-]*-spec\.ts$/.test(e.name)) out.push(p);
    }
  };
  for (const top of ['apps', 'libs']) {
    for (const pkg of fs.readdirSync(path.join(ROOT, top), { withFileTypes: true })) {
      const src = path.join(ROOT, top, pkg.name, 'src');
      if (pkg.isDirectory() && fs.existsSync(src)) walk(src);
    }
  }
  return out;
}

const rel = (p: string): string => path.relative(ROOT, p).split(path.sep).join('/');

/** Files whose SQL reads the ended rule (Task 27 report A.2). */
const USERS_OF_THE_RULE = [
  'apps/coreapi/src/modules/notifications/notifications.query.ts',
  'apps/coreapi/src/services/doclink/doclink-create-gate.ts',
  'apps/coreapi/src/services/user-dashboard/activity-feed.query.ts',
  'apps/realtime-server/src/events/realtime-access-sweep.ts',
  'apps/realtime-server/src/events/realtime-socket-access.ts',
  'apps/realtime-server/src/services/session/realtime-entry.service.ts',
  'apps/realtime-server/src/services/session/session-access-gate.ts',
  'apps/socket-app/src/events/socket-room-access.ts',
  'libs/permissions/src/case-access-limit.ts',
  'libs/permissions/src/case-membership.ts',
  'libs/permissions/src/case-object-change.ts',
  'libs/permissions/src/mark-audience.ts',
].sort();

describe('access limit: one ended rule, and a super admin is never ended (Task 27 R2)', () => {
  const files = sources().map((p) => ({ p: rel(p), text: fs.readFileSync(p, 'utf8') }));

  it('no production SQL compares "dAccessEnd" itself', () => {
    const inline = files
      .filter((f) => /"dAccessEnd"\s*(<=|>=|<|>|=|IS\s+(NOT\s+)?NULL)/i.test(f.text) || /now\(\)\s*(<=|>=|<|>)\s*[\w.]*"dAccessEnd"/i.test(f.text))
      .map((f) => f.p);
    expect(inline).toEqual([]);
  });

  it('every file that reads the ended rule calls public.et_case_access_ended (pinned list)', () => {
    const users = files.filter((f) => /et_case_access_ended\s*\(/.test(f.text.replace(/^\s*(\*|\/\/).*$/gm, ''))).map((f) => f.p).sort();
    expect(users).toEqual(USERS_OF_THE_RULE);
  });

  it('the newest migration that defines et_case_access_ended excludes a current super admin', () => {
    const defining = fs.readdirSync(MIGRATIONS)
      .filter((n) => n.endsWith('.up.sql'))
      .sort()
      .filter((n) => /CREATE OR REPLACE FUNCTION public\.et_case_access_ended\(/.test(fs.readFileSync(path.join(MIGRATIONS, n), 'utf8')));
    expect(defining.at(-1)).toBe('2026-12-06d_access_limit_super_admin_never_ended.up.sql');
    const text = fs.readFileSync(path.join(MIGRATIONS, defining.at(-1)!), 'utf8').replace(/\s+/g, ' ');
    const body = text.slice(text.indexOf('CREATE OR REPLACE FUNCTION public.et_case_access_ended('));
    expect(body.slice(0, body.indexOf('$fn$;'))).toContain(
      'AND NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = p_userid AND u."isAdmin" IS TRUE)');
  });
});
