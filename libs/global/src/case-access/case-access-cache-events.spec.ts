import { MessagePattern } from '@nestjs/microservices';
import { CASE_ACCESS_STATE_BATCH_SQL, CASE_ACCESS_MEMBERSHIP_BATCH_SQL } from '@app/permissions';
import { CaseAccessGate, CASE_ACCESS_SERVICE_PASS_TTL_MS } from './case-access-gate';
import { CASE_ACCESS_CHANGED_TOPIC } from './case-access-changed';
import { CaseAccessCacheEventsController, forgetCaseAccessChange } from './case-access-cache-events';

/*
 * Task 30 fix round 1 (I2): on CASE-ACCESS-CHANGED every process that runs the HTTP gate drops its cached verdicts for
 * the named users and case. coreapi and realtime-server consume the topic (coreapi through the shared controller here,
 * realtime-server through its existing AuthEventsController); every gate process caches a pass at most
 * CASE_ACCESS_SERVICE_PASS_TTL_MS (10 s), the bound for the apps that do not consume the topic.
 */
const U1 = '11111111-1111-4111-8111-111111111111';
const U2 = '22222222-2222-4222-8222-222222222222';
const C1 = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const C2 = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';

/** A gate whose database answers from `rows` (user -> case -> active?), with a clock the test moves. */
function world() {
  const active: Record<string, Record<string, boolean>> = { [U1]: { [C1]: true, [C2]: true }, [U2]: { [C1]: true } };
  let t = 1_000_000;
  let queries = 0;
  const gate = new CaseAccessGate({
    now: () => t,
    passTtlMs: CASE_ACCESS_SERVICE_PASS_TTL_MS,
    query: async (sql, params) => {
      if (sql !== CASE_ACCESS_STATE_BATCH_SQL && sql !== CASE_ACCESS_MEMBERSHIP_BATCH_SQL) return null;
      queries++;
      const user = params[0] as string;
      return (params[1] as string[]).map((c) => {
        const has = c in (active[user] ?? {});
        const on = has && active[user][c];
        return { nCaseid: c, bMember: on, bEnded: false, bRevoked: has && !on };
      });
    },
  });
  return { gate, active, advance: (ms: number) => { t += ms; }, queries: () => queries };
}
const check = (g: CaseAccessGate, user: string, nCaseid: string) => g.check({ userId: user, isAdmin: false }, [{ nCaseid }], { limit: false });

describe('the gate cache follows CASE-ACCESS-CHANGED (Task 30 fix round 1, I2)', () => {
  it('the production pass TTL is 10 000 ms', () => expect(CASE_ACCESS_SERVICE_PASS_TTL_MS).toBe(10_000));

  it('coreapi (consumer): deactivated, the next request 500 ms later is refused', async () => {
    const w = world();
    expect(await check(w.gate, U1, C1)).toEqual({ kind: 'pass' });
    w.active[U1][C1] = false; // permission/usermanage made U1 inactive in C1 (in another process)
    await new CaseAccessCacheEventsController(w.gate as any).onCaseAccessChanged({ value: { nCaseid: C1, userIds: [U1] } });
    w.advance(500);
    expect(await check(w.gate, U1, C1)).toEqual({ kind: 'revoked', nCaseid: C1 });
  });

  it('an app without the consumer: the cached pass is served at most 10 s, then the refusal is seen', async () => {
    const w = world();
    expect(await check(w.gate, U1, C1)).toEqual({ kind: 'pass' });
    w.active[U1][C1] = false;
    w.advance(9_999);
    expect(await check(w.gate, U1, C1)).toEqual({ kind: 'pass' }); // still cached: the stated bound
    w.advance(1);
    expect(await check(w.gate, U1, C1)).toEqual({ kind: 'revoked', nCaseid: C1 });
  });

  it('forgetCaseAccessChange: users + case -> those users in that case; case only -> everyone in it; users only -> those users everywhere; neither -> everything', async () => {
    const w = world();
    const warm = async () => { await check(w.gate, U1, C1); await check(w.gate, U1, C2); await check(w.gate, U2, C1); };
    await warm();
    expect(w.gate.size.state).toBe(3);
    forgetCaseAccessChange(w.gate, { nCaseid: C1, userIds: [U1] });
    expect(w.gate.size.state).toBe(2);
    await warm();
    forgetCaseAccessChange(w.gate, { nCaseid: C1, userIds: [] });
    expect(w.gate.size.state).toBe(1);
    await warm();
    forgetCaseAccessChange(w.gate, { nCaseid: null, userIds: [U1] });
    expect(w.gate.size.state).toBe(1);
    await warm();
    forgetCaseAccessChange(w.gate, { nCaseid: null, userIds: [] });
    expect(w.gate.size.state).toBe(0);
  });

  it('a message that is not one forgets nothing; a missing gate is no failure', async () => {
    const w = world();
    await check(w.gate, U1, C1);
    const c = new CaseAccessCacheEventsController(w.gate as any);
    await c.onCaseAccessChanged('garbage');
    await c.onCaseAccessChanged(null);
    expect(w.gate.size.state).toBe(1);
    await expect(new CaseAccessCacheEventsController(undefined).onCaseAccessChanged({ nCaseid: C1, userIds: [U1] })).resolves.toBeUndefined();
  });

  it('the controller handles the CASE-ACCESS-CHANGED topic', () => {
    const pattern = Reflect.getMetadata('microservices:pattern', CaseAccessCacheEventsController.prototype.onCaseAccessChanged);
    expect(pattern).toEqual([CASE_ACCESS_CHANGED_TOPIC]);
    expect(MessagePattern).toBeDefined();
  });
});
