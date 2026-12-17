import { ForbiddenException } from '@nestjs/common';
import * as fs from 'fs';
import * as path from 'path';
import { SESSION_ACCESS_SQL } from '../../events/realtime-socket-access';
import { assertCanCreateFact, FACT_CREATE_TARGET_SQL } from './fact-create-gate';

/*
 * Task 31 fix round 3 (I3): the session-assignee exception of the shared create rule (fix1-M1) is opt-in. Only the four
 * fact-create routes pass `allowSessionAssignee` (insertquickfact, insertfact incl. the single-call save,
 * livecapture-context, captureline incl. its single-call path). The DocLink create gate, coreapi (fact, weblink,
 * doclink) and every other caller stay member-only.
 */
const ME = '11111111-1111-4111-8111-111111111111';
const CASE = '22222222-2222-4222-8222-222222222222';
const SES = '33333333-3333-4333-8333-333333333333';

function db(bMember: boolean, bAssignedSession: boolean) {
  return {
    rowQuery: jest.fn(async (text: string) => {
      if (text === FACT_CREATE_TARGET_SQL) {
        return { success: true, data: [{ nCaseid: CASE, bCase: true, bMember, bDocInCase: true, bSessionInCase: true, bAssignedSession }] };
      }
      if (text === SESSION_ACCESS_SQL) return { success: true, data: [{ '?column?': 1 }] };
      return { success: true, data: [] };
    }),
  } as any;
}
const user = { userId: ME } as any;
const body = { nCaseid: CASE, nSesid: SES };

describe('realtime fact create gate: the assignee exception is opt-in (Task 31 fix round 3, I3)', () => {
  it('an assignee is refused without the option and served with it', async () => {
    await expect(assertCanCreateFact(db(false, true), user, body)).rejects.toBeInstanceOf(ForbiddenException);
    await expect(assertCanCreateFact(db(false, true), user, body, { allowSessionAssignee: true })).resolves.toBeUndefined();
  });

  it('a member is served either way; a person neither member nor assigned is refused either way', async () => {
    await expect(assertCanCreateFact(db(true, false), user, body)).resolves.toBeUndefined();
    await expect(assertCanCreateFact(db(true, false), user, body, { allowSessionAssignee: true })).resolves.toBeUndefined();
    await expect(assertCanCreateFact(db(false, false), user, body, { allowSessionAssignee: true })).rejects.toBeInstanceOf(ForbiddenException);
  });

  it('only the fact-create call sites pass the option (source scan of apps and libs)', () => {
    const repo = path.resolve(__dirname, '..', '..', '..', '..', '..');
    const found: string[] = [];
    const walk = (dir: string) => {
      for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
        const p = path.join(dir, e.name);
        if (e.isDirectory()) { if (e.name !== 'node_modules' && e.name !== 'dist') walk(p); continue; }
        if (!e.name.endsWith('.ts') || e.name.endsWith('.spec.ts')) continue;
        const text = fs.readFileSync(p, 'utf8');
        const n = (text.match(/allowSessionAssignee:\s*true/g) ?? []).length;
        if (n) found.push(`${path.relative(repo, p).replace(/\\/g, '/')} x${n}`);
      }
    };
    walk(path.join(repo, 'apps'));
    walk(path.join(repo, 'libs'));
    expect(found.sort()).toEqual([
      'apps/realtime-server/src/services/fact/fact.service.ts x1', // FACT_CREATE_ROUTE, used by the three calls below
      'apps/realtime-server/src/services/fact/live-qfact-capture.ts x2',
      'apps/realtime-server/src/services/fact/live-qfact-single-call.ts x1',
    ]);
    const svc = fs.readFileSync(path.join(repo, 'apps/realtime-server/src/services/fact/fact.service.ts'), 'utf8');
    expect(svc.split('assertCanCreateFact(this.db, user, body, FACT_CREATE_ROUTE)').length - 1).toBe(3);
    expect(svc.split('assertCanCreateFact(').length - 1).toBe(3);
  });
});
