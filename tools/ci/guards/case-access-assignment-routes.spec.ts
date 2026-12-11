import * as fs from 'fs';
import * as path from 'path';

/*
 * Task 30 fix round 1 (C1, controller ruling 2026-12-06): the explicit allow-list of route handlers where a session
 * assignment alone is a legitimate way in (@CaseAccessAssignmentRoute, @app/permissions case-access-limit.ts). On these
 * handlers only, the case-access interceptor lets a `revoked` verdict (team rows in the case, none active) through to
 * the route's own rule, which is what a person with no row gets. Families: the live session read through the session
 * gate, and the own-object helpers (the B1 own-work exception); fix round 2 (N3): permission/permissionlist, which answers
 * a caller with no active row the removed-person answer. A new entry, or one dropped, fails here and has to be
 * reviewed (and the Task 30 report's allow-list table updated).
 */
const ROOT = path.resolve(__dirname, '..', '..', '..');

const EXPECTED: readonly string[] = [
  'apps/coreapi/src/controllers/assign/assign.controller.ts :: assignContact',
  'apps/coreapi/src/controllers/assign/assign.controller.ts :: assigtag',
  'apps/coreapi/src/controllers/assign/assign.controller.ts :: unassigcontact',
  'apps/coreapi/src/controllers/assign/assign.controller.ts :: unassigtag',
  'apps/coreapi/src/controllers/assign/assign.controller.ts :: viewTask',
  'apps/coreapi/src/controllers/assign/assign.controller.ts :: viewcontact',
  'apps/coreapi/src/controllers/assign/assign.controller.ts :: viewtag',
  'apps/coreapi/src/controllers/bundle/bundles.controller.ts :: deleteSavedSearch',
  'apps/coreapi/src/controllers/fact/fact.controller.ts :: getFactContact',
  'apps/coreapi/src/controllers/fact/fact.controller.ts :: getFactIssuelinks',
  'apps/coreapi/src/controllers/fact/fact.controller.ts :: getFactdetail',
  'apps/coreapi/src/controllers/fact/fact.controller.ts :: getFactlinks',
  'apps/coreapi/src/controllers/fact/fact.controller.ts :: getFactshared',
  'apps/coreapi/src/controllers/fact/fact.controller.ts :: getFacttask',
  'apps/coreapi/src/controllers/navigation/navigation.controller.ts :: sharedusers',
  'apps/coreapi/src/controllers/permission/permission.controller.ts :: getUserpermissionList',
  'apps/coreapi/src/controllers/weblink/weblink.controller.ts :: deleteWeb',
  'apps/realtime-server/src/controllers/fact/fact.controller.ts :: deleteHighlights',
  'apps/realtime-server/src/controllers/fact/fact.controller.ts :: getFactContact',
  'apps/realtime-server/src/controllers/fact/fact.controller.ts :: getFactDetail',
  'apps/realtime-server/src/controllers/fact/fact.controller.ts :: getFacttask',
  'apps/realtime-server/src/controllers/fact/fact.controller.ts :: getFactshared',
  'apps/realtime-server/src/controllers/fact/fact.controller.ts :: insertHighlights',
  'apps/realtime-server/src/controllers/feed/feed.controller.ts :: getList',
  'apps/realtime-server/src/controllers/feed/feed.controller.ts :: getTotalPages',
  'apps/realtime-server/src/controllers/issue/issue.controller.ts :: insertHighlights',
  'apps/realtime-server/src/controllers/issue/issue.controller.ts :: removemultihighlights',
  'apps/realtime-server/src/controllers/session/realtime-entry.controller.ts :: notifications',
  'apps/realtime-server/src/controllers/session/realtime-entry.controller.ts :: status',
  'apps/realtime-server/src/controllers/session/session.controller.ts :: getActiveSessionDetail',
  'apps/realtime-server/src/controllers/session/session.controller.ts :: getRealtimeSessionData',
  'apps/realtime-server/src/controllers/session/session.controller.ts :: getSessionByCaseId',
  'apps/realtime-server/src/controllers/session/session.controller.ts :: joiningLog',
  'apps/realtime-server/src/controllers/transcript/transcript.controller.ts :: sessionCombo',
  'libs/rt-features/src/doclink/http/doclink-live.controller.ts :: shared',
  'libs/rt-features/src/doclink/http/doclink.controller.ts :: detail',
  'libs/rt-features/src/doclink/http/doclink.controller.ts :: remove',
  'libs/rt-features/src/factsheet/http/factsheet-live.controller.ts :: annotation',
  'libs/rt-features/src/factsheet/http/factsheet-live.controller.ts :: permissions',
  'libs/rt-features/src/factsheet/http/factsheet.controller.ts :: contacts',
  'libs/rt-features/src/factsheet/http/factsheet.controller.ts :: detail',
  'libs/rt-features/src/factsheet/http/factsheet.controller.ts :: issues',
  'libs/rt-features/src/factsheet/http/factsheet.controller.ts :: links',
  'libs/rt-features/src/factsheet/http/factsheet.controller.ts :: shared',
  'libs/rt-features/src/factsheet/http/factsheet.controller.ts :: tasks',
];

function sources(): string[] {
  const out: string[] = [];
  const walk = (dir: string): void => {
    for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
      if (e.name === 'node_modules') continue;
      const p = path.join(dir, e.name);
      if (e.isDirectory()) walk(p);
      else if (e.name.endsWith('.ts') && !e.name.endsWith('.spec.ts')) out.push(p);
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

/** `<file> :: <method>` for each @CaseAccessAssignmentRoute(...) use, the method being the next signature below it. */
export function markedHandlers(rel: string, text: string): string[] {
  const lines = text.split(/\r?\n/);
  const out: string[] = [];
  lines.forEach((line, i) => {
    if (!/^\s*@CaseAccessAssignmentRoute\(/.test(line)) return;
    for (let j = i + 1; j < lines.length; j++) {
      if (/^\s*@/.test(lines[j])) continue;
      const m = /^\s*(?:async\s+)?([A-Za-z_]\w*)\s*\(/.exec(lines[j]);
      out.push(`${rel} :: ${m ? m[1] : '?'}`);
      return;
    }
  });
  return out;
}

describe('the assignment allow-list of the case-access gate (Task 30 fix round 1, C1)', () => {
  it('is exactly the reviewed list', () => {
    const found: string[] = [];
    for (const file of sources()) {
      const text = fs.readFileSync(file, 'utf8');
      if (!text.includes('@CaseAccessAssignmentRoute(')) continue;
      found.push(...markedHandlers(path.relative(ROOT, file).split(path.sep).join('/'), text));
    }
    expect(found.sort()).toEqual([...EXPECTED].sort());
  });

  it('reads the method under a marker, past other decorators', () => {
    const text = "  @CaseAccessAssignmentRoute('x')\n  @Get('a')\n  async read(@Query() q: any) {}\n";
    expect(markedHandlers('f.ts', text)).toEqual(['f.ts :: read']);
  });
});
