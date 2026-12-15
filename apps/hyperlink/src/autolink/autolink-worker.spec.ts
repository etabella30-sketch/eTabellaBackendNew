import { buildWorkerEnv, spawnAutolinkWorker } from './autolink-worker';

/**
 * The worker handle is tested against a real child process: node running a tiny JSON-lines echo in place of Python.
 * `sleep` makes it wait (to test the timeout); `die` makes it exit.
 */
const ECHO = `
const rl = require('readline').createInterface({ input: process.stdin });
rl.on('line', (l) => {
  const m = JSON.parse(l);
  if (m.op === 'die') process.exit(3);
  if (m.op === 'quit') { process.stdout.write(JSON.stringify({ op: 'quit', ok: true }) + '\\n'); process.exit(0); }
  const reply = () => process.stdout.write(JSON.stringify({ op: m.op, ok: true, id: m.id, env: process.env.AUTOLINK_T }) + '\\n');
  if (m.op === 'sleep') setTimeout(reply, 5000); else reply();
});
`;

function worker(log: string[] = []) {
  return spawnAutolinkWorker({
    python: process.execPath, script: '-e', args: [ECHO], env: { ...process.env, AUTOLINK_T: 'seen' }, log: (m) => log.push(m),
  });
}

describe('spawnAutolinkWorker', () => {
  it('answers requests in order, one reply line each', async () => {
    const w = worker();
    const [a, b] = await Promise.all([w.request({ op: 'file', id: 'f1' }, 5000), w.request({ op: 'file', id: 'f2' }, 5000)]);
    expect([a.id, b.id]).toEqual(['f1', 'f2']);
    expect(a.env).toBe('seen');
    await w.close();
    expect(w.alive).toBe(false);
  });

  it('a request that takes too long stops the worker and fails with timeout', async () => {
    const w = worker();
    await expect(w.request({ op: 'sleep', id: 'slow' }, 200)).rejects.toThrow('timeout');
    expect(w.alive).toBe(false);
    await expect(w.request({ op: 'file', id: 'f' }, 1000)).rejects.toThrow('worker stopped');
  });

  it('a worker that exits fails what it was asked', async () => {
    const log: string[] = [];
    const w = worker(log);
    await expect(w.request({ op: 'die' }, 5000)).rejects.toThrow('worker stopped');
    expect(w.alive).toBe(false);
  });

  it('a program that cannot be started fails at once', async () => {
    const w = spawnAutolinkWorker({ python: 'no-such-python-xyz', script: 'x.py', env: {}, log: () => undefined });
    await expect(w.request({ op: 'refs' }, 5000)).rejects.toThrow('worker stopped');
  });
});

describe('buildWorkerEnv (secrets only in the environment, nothing else of the server)', () => {
  const get = (k: string) => ({
    DO_SPACES_KEY: 'k', DO_SPACES_SECRET: 's', DO_SPACES_ENDPOINT: 'https://sgp1.example', DO_SPACES_BUCKET_NAME: 'b', DO_S3: 'MINIO',
  } as Record<string, string>)[k];

  it('passes storage settings and the basics, never database or other server secrets', () => {
    const env = buildWorkerEnv(get, { PATH: '/bin', SystemRoot: 'C:\\Windows', TEMP: '/t', DB_PASSWORD: 'x', JWT_SECRET: 'y', REDIS_PASSWORD: 'z' });
    expect(env).toEqual({
      PATH: '/bin', SystemRoot: 'C:\\Windows', TEMP: '/t', PYTHONIOENCODING: 'UTF-8', PYTHONUNBUFFERED: '1', PYTHONDONTWRITEBYTECODE: '1',
      DO_SPACES_KEY: 'k', DO_SPACES_SECRET: 's', DO_SPACES_ENDPOINT: 'https://sgp1.example', DO_SPACES_BUCKET_NAME: 'b', DO_S3: 'MINIO',
    });
  });
});
