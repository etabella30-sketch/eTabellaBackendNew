import { ChildProcess, spawn } from 'child_process';
import { createInterface } from 'readline';

/**
 * One Python link finder (assets/pythons/hyperlink/autolink_worker.py): a long-running process that answers one JSON
 * line per request, in order. Storage credentials reach it only through its environment (buildWorkerEnv), never its
 * command line, and nothing of the command or environment is logged (plan auto-hyperlink-2026-12-15, P1).
 */
export interface AutolinkWorker {
  readonly alive: boolean;
  /** Sends one request; rejects with 'timeout' (the worker is then stopped) or 'worker stopped'. */
  request(msg: Record<string, unknown>, timeoutMs: number): Promise<any>;
  /** Asks the worker to quit, and stops it if it does not within a few seconds. */
  close(): Promise<void>;
}

export interface WorkerSpawnOptions {
  python: string;
  script: string;
  /** Extra arguments after the script (tests only). */
  args?: string[];
  env: NodeJS.ProcessEnv;
  log: (msg: string) => void;
}

interface Pending {
  resolve: (v: any) => void;
  reject: (e: Error) => void;
  timer: NodeJS.Timeout;
}

const QUIT_WAIT_MS = 5000;

export function spawnAutolinkWorker(o: WorkerSpawnOptions): AutolinkWorker {
  const pending: Pending[] = [];
  let alive = true;
  let child: ChildProcess | null = null;

  const failAll = (why: string) => {
    alive = false;
    for (const p of pending.splice(0)) {
      clearTimeout(p.timer);
      p.reject(new Error(why));
    }
  };
  const stop = () => {
    if (child && child.exitCode === null && !child.killed) {
      try { child.kill('SIGKILL'); } catch { /* already gone */ }
    }
  };

  try {
    child = spawn(o.python, [o.script, ...(o.args ?? [])], { env: o.env, stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true });
  } catch {
    alive = false;
  }

  if (child) {
    const lines = createInterface({ input: child.stdout! });
    lines.on('line', (line) => {
      const p = pending.shift();
      if (!p) return;
      clearTimeout(p.timer);
      try {
        p.resolve(JSON.parse(line));
      } catch {
        p.reject(new Error('bad reply'));
      }
    });
    child.stderr!.on('data', (d: Buffer) => {
      const text = d.toString().trim();
      if (text) o.log(`link finder: ${text.slice(0, 500)}`);
    });
    child.stdin!.on('error', () => failAll('worker stopped'));
    child.on('error', () => failAll('worker stopped'));
    child.on('exit', () => failAll('worker stopped'));
  }

  return {
    get alive() {
      return alive;
    },
    request(msg, timeoutMs) {
      if (!alive || !child) return Promise.reject(new Error('worker stopped'));
      return new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
          failAll('timeout');
          stop();
        }, timeoutMs);
        pending.push({ resolve, reject, timer });
        try {
          child!.stdin!.write(JSON.stringify(msg) + '\n');
        } catch {
          failAll('worker stopped');
        }
      });
    },
    async close() {
      if (!alive || !child) {
        alive = false;
        return;
      }
      const c = child;
      if (c.exitCode !== null || c.signalCode !== null) {
        alive = false;
        return;
      }
      const exited = new Promise<void>((r) => c.once('exit', () => r()));
      try {
        c.stdin!.write(JSON.stringify({ op: 'quit' }) + '\n');
        c.stdin!.end();
      } catch { /* exits below */ }
      const t = setTimeout(stop, QUIT_WAIT_MS);
      await exited;
      clearTimeout(t);
      alive = false;
    },
  };
}

/** What the worker's environment may hold: the basics a process needs, and the file storage settings. */
const BASICS = ['PATH', 'Path', 'SystemRoot', 'SYSTEMROOT', 'TEMP', 'TMP', 'TMPDIR', 'HOME', 'USERPROFILE', 'LANG', 'LC_ALL'];
const STORAGE = ['DO_SPACES_KEY', 'DO_SPACES_SECRET', 'DO_SPACES_ENDPOINT', 'DO_SPACES_BUCKET_NAME', 'DO_SPACES_REGION', 'DO_S3'];

export function buildWorkerEnv(get: (key: string) => string | undefined, base: NodeJS.ProcessEnv = process.env): NodeJS.ProcessEnv {
  const env: NodeJS.ProcessEnv = {};
  for (const k of BASICS) if (base[k] !== undefined) env[k] = base[k];
  env['PYTHONIOENCODING'] = 'UTF-8';
  env['PYTHONUNBUFFERED'] = '1';
  env['PYTHONDONTWRITEBYTECODE'] = '1';
  for (const k of STORAGE) {
    const v = get(k);
    if (v !== undefined && v !== null && v !== '') env[k] = String(v);
  }
  return env;
}
