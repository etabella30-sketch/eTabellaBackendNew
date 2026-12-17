import { AUTOLINK_LOCK_TTL_S, SectionLock, autolinkLockKey } from './autolink-lock';

/** A Redis stand-in with SET NX EX and the two compare scripts. */
function fakeRedis() {
  const store = new Map<string, { v: string; ttl: number }>();
  return {
    store,
    async set(key: string, value: string, ex: string, ttl: number, nx: string) {
      expect([ex, nx]).toEqual(['EX', 'NX']);
      if (store.has(key)) return null;
      store.set(key, { v: value, ttl });
      return 'OK';
    },
    async eval(script: string, n: number, key: string, owner: string, ttl?: number) {
      expect(n).toBe(1);
      const cur = store.get(key);
      if (!cur || cur.v !== owner) return 0;
      if (script.includes("'DEL'")) { store.delete(key); return 1; }
      cur.ttl = Number(ttl);
      return 1;
    },
  };
}

describe('SectionLock (one Auto hyperlink run per section)', () => {
  it('the first run takes the section; a second is told it is busy', async () => {
    const r = fakeRedis();
    const lock = new SectionLock(r);
    await expect(lock.acquire('s1', 'run-a')).resolves.toBe('ok');
    await expect(lock.acquire('s1', 'run-b')).resolves.toBe('busy');
    await expect(lock.acquire('s2', 'run-b')).resolves.toBe('ok');
    expect(r.store.get(autolinkLockKey('s1'))).toEqual({ v: 'run-a', ttl: AUTOLINK_LOCK_TTL_S });
  });

  it('only the run that holds the section can renew or release it', async () => {
    const r = fakeRedis();
    const lock = new SectionLock(r, 60);
    await lock.acquire('s1', 'run-a');
    r.store.get(autolinkLockKey('s1'))!.ttl = 5;
    await lock.renew('s1', 'run-b');
    await lock.release('s1', 'run-b');
    expect(r.store.get(autolinkLockKey('s1'))).toEqual({ v: 'run-a', ttl: 5 });
    await lock.renew('s1', 'run-a');
    expect(r.store.get(autolinkLockKey('s1'))!.ttl).toBe(60);
    await lock.release('s1', 'run-a');
    expect(r.store.has(autolinkLockKey('s1'))).toBe(false);
  });

  it('Redis down: acquire says so; renew and release never throw', async () => {
    const down = { set: async () => { throw new Error('down'); }, eval: async () => { throw new Error('down'); } };
    const lock = new SectionLock(down);
    await expect(lock.acquire('s1', 'a')).resolves.toBe('down');
    await expect(lock.renew('s1', 'a')).resolves.toBeUndefined();
    await expect(lock.release('s1', 'a')).resolves.toBeUndefined();
  });
});
