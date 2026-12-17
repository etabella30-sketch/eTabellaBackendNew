/**
 * One Auto hyperlink run per section at a time (plan auto-hyperlink-2026-12-15, phase B, P5): two runs on the same
 * section would replace each other's links file by file. A Redis key held by the run (its owner token), renewed while
 * it works and released at its end; it expires on its own if the app stops.
 */
export interface LockRedis {
  set(key: string, value: string, ...args: (string | number)[]): Promise<unknown>;
  eval(script: string, numKeys: number, ...args: (string | number)[]): Promise<unknown>;
}

export type LockResult = 'ok' | 'busy' | 'down';

/** Long enough for a run that waits in the queue behind others; renewed after every file. */
export const AUTOLINK_LOCK_TTL_S = 2 * 60 * 60;

export function autolinkLockKey(nSectionid: string): string {
  return `AUTOLINK/LOCK/${nSectionid}`;
}

// Only the owner may renew or free the key.
const RENEW = "if redis.call('GET', KEYS[1]) == ARGV[1] then return redis.call('EXPIRE', KEYS[1], ARGV[2]) else return 0 end";
const RELEASE = "if redis.call('GET', KEYS[1]) == ARGV[1] then return redis.call('DEL', KEYS[1]) else return 0 end";

export class SectionLock {
  constructor(private readonly redis: LockRedis, private readonly ttlS = AUTOLINK_LOCK_TTL_S) {}

  async acquire(nSectionid: string, owner: string): Promise<LockResult> {
    try {
      const r = await this.redis.set(autolinkLockKey(nSectionid), owner, 'EX', this.ttlS, 'NX');
      return r === 'OK' ? 'ok' : 'busy';
    } catch {
      return 'down';
    }
  }

  async renew(nSectionid: string, owner: string): Promise<void> {
    try {
      await this.redis.eval(RENEW, 1, autolinkLockKey(nSectionid), owner, this.ttlS);
    } catch {
      /* the key expires on its own */
    }
  }

  async release(nSectionid: string, owner: string): Promise<void> {
    try {
      await this.redis.eval(RELEASE, 1, autolinkLockKey(nSectionid), owner);
    } catch {
      /* the key expires on its own */
    }
  }
}
