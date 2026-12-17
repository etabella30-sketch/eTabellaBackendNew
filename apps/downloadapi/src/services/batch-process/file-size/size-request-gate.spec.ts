import { SizeRequestGate } from './size-request-gate';

const sleep = (ms: number) => new Promise<void>(resolve => setTimeout(resolve, ms));
const gate = (over: Partial<ConstructorParameters<typeof SizeRequestGate>[0]> = {}) =>
  new SizeRequestGate({ maxPerSecond: 1000, budgetMs: 60_000, now: () => Date.now(), sleep, random: () => 0, ...over });

describe('SizeRequestGate', () => {
  beforeEach(() => jest.useFakeTimers({ now: 1_000_000 }));
  afterEach(() => jest.useRealTimers());

  it('rate cap: never more than maxPerSecond starts in any 1 s window', async () => {
    const g = gate({ maxPerSecond: 50 });
    const starts: number[] = [];
    const all = Promise.all(Array.from({ length: 120 }, () => g.acquire().then(t => starts.push(t))));
    await jest.advanceTimersByTimeAsync(5_000);
    await all;
    starts.sort((a, b) => a - b);
    let peak = 0;
    for (const t of starts) peak = Math.max(peak, starts.filter(s => s >= t && s < t + 1000).length);
    expect(peak).toBeLessThanOrEqual(50);
    expect(starts[starts.length - 1] - starts[0]).toBeGreaterThanOrEqual(119 * 20);
  });

  it('after a throttle every later request waits for the shared pause (at least 250 ms)', async () => {
    const g = gate();
    const t0 = await g.acquire();
    g.throttled(t0, 'HTTP 503', 'a');
    let started = 0;
    const p = g.acquire().then(t => (started = t));
    await jest.advanceTimersByTimeAsync(249);
    expect(started).toBe(0);
    await jest.advanceTimersByTimeAsync(1_000);
    await p;
    expect(started - t0).toBeGreaterThanOrEqual(250);
  });

  it('errors from requests sent before the pause do not make the pause longer', async () => {
    const g = gate({ random: () => 0.999 });
    const all = Promise.all(Array.from({ length: 10 }, () => g.acquire()));
    await jest.advanceTimersByTimeAsync(20);
    for (const t of await all) g.throttled(t, 'HTTP 503', 'x');
    const before = Date.now();
    const p = g.acquire();
    await jest.advanceTimersByTimeAsync(600);
    expect((await p) - before).toBeLessThanOrEqual(500);
  });

  it('gives up after budgetMs of continuous throttling, and later requests get the same error', async () => {
    const g = gate();
    const t0 = Date.now();
    let failure: Error | null = null;
    while (!failure) {
      const t = await (async () => {
        const p = g.acquire();
        await jest.advanceTimersByTimeAsync(20_000);
        return p;
      })();
      try {
        g.throttled(t, 'HTTP 503', 'doc/last.pdf');
      } catch (e) {
        failure = e as Error;
      }
    }
    expect(Date.now() - t0).toBeGreaterThanOrEqual(60_000);
    expect(failure.message).toMatch(/^Storage busy: Spaces kept refusing size checks for \d+ s \(HTTP 503, last file "doc\/last\.pdf"\)$/);
    await expect(g.acquire()).rejects.toBe(failure);
  });

  it('a success after the pause resets the back-off and the budget', async () => {
    const g = gate({ random: () => 0.999 });
    for (let i = 0; i < 3; i++) {
      const p = g.acquire();
      await jest.advanceTimersByTimeAsync(11_000);
      g.throttled(await p, 'HTTP 503', 'x');
    }
    const p = g.acquire();
    await jest.advanceTimersByTimeAsync(11_000);
    g.succeeded(await p);
    const q = g.acquire();
    await jest.advanceTimersByTimeAsync(1);
    g.throttled(await q, 'HTTP 503', 'x');
    const before = Date.now();
    const r = g.acquire();
    await jest.advanceTimersByTimeAsync(600);
    expect((await r) - before).toBeLessThanOrEqual(500);
  });

  it('a success of a request sent before the latest refusal still resets the back-off (one bad file among good ones)', async () => {
    const g = gate({ random: () => 0.999 });
    for (let i = 0; i < 5; i++) {
      // After each pause the bad file goes first and is refused at once; a good file sent
      // just after it (before that refusal) is accepted a moment later.
      const all = Promise.all([g.acquire(), g.acquire()]);
      await jest.advanceTimersByTimeAsync(20_000);
      const [bad, good] = await all;
      g.throttled(bad, 'HTTP 503', 'bad');
      g.succeeded(good);
    }
    const before = Date.now();
    const r = g.acquire();
    await jest.advanceTimersByTimeAsync(600);
    expect((await r) - before).toBeLessThanOrEqual(500);
  });

  it('fail(err) makes every later acquire reject with that error', async () => {
    const g = gate();
    const err = new Error('boom');
    g.fail(err);
    await expect(g.acquire()).rejects.toBe(err);
    expect(g.failure).toBe(err);
  });

  it('reports each new pause once, with its length and wave', async () => {
    const pauses: Array<{ pauseMs: number; wave: number; reason: string }> = [];
    const g = gate({ onPause: info => pauses.push(info) });
    const all = Promise.all([g.acquire(), g.acquire(), g.acquire()]);
    await jest.advanceTimersByTimeAsync(20);
    for (const t of await all) g.throttled(t, 'HTTP 503', 'x');
    expect(pauses).toEqual([expect.objectContaining({ pauseMs: 250, wave: 1, reason: 'HTTP 503' })]);
  });
});
