import { Inject, Injectable } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { InjectQueue } from '@nestjs/bull';
import { Queue } from 'bull';
import { randomUUID } from 'crypto';
import { dirname, join } from 'path';
import { DbService } from '@app/global/db/pg/db.service';
import { ProcessTracker } from '@app/global/utility/process-tracker/process-tracker';
import { UtilityService } from '../services/utility/utility.service';
import { AutolinkKinds, autolinkStartReq } from './autolink.interface';
import { AutolinkJob, AutolinkNotice, AutolinkRunner } from './autolink-runner';
import { LockResult } from './autolink-lock';
import { buildWorkerEnv, spawnAutolinkWorker } from './autolink-worker';

/** v2.1: how a run of one kind is labelled in Admin > Processes (both kinds keep today's label). */
const KINDS_LABEL: Record<AutolinkKinds, string> = { TE: '', T: ', tab references only', E: ', exhibit numbers only' };

export const AUTOLINK_QUEUE = 'autolink-queue';
export const AUTOLINK_LOCK = 'AUTOLINK_LOCK';

export interface AutolinkLock {
  acquire(nSectionid: string, owner: string): Promise<LockResult>;
  renew(nSectionid: string, owner: string): Promise<void>;
  release(nSectionid: string, owner: string): Promise<void>;
}

const TRY_AGAIN = { msg: -1, value: 'Try again' };

function firstRow(res: unknown): Record<string, any> | null {
  const r = res as { success?: boolean; data?: unknown[][] } | null;
  if (!r || r.success === false || !Array.isArray(r.data) || !Array.isArray(r.data[0])) return null;
  return (r.data[0][0] as Record<string, any>) ?? null;
}

/**
 * Auto hyperlink v2 (plan auto-hyperlink-2026-12-15, phase B). start() is POST autolink/start (after JwtMiddleware,
 * HyperlinkKeyMiddleware: Case Admin with Auto hyperlink, and the case access gate): it checks what is to be linked,
 * takes the section (one run per section), records a waiting run in Admin > Processes and queues it. runJob() is the
 * queue worker's side.
 */
@Injectable()
export class AutolinkService {
  constructor(
    private readonly db: DbService,
    private readonly config: ConfigService,
    @InjectQueue(AUTOLINK_QUEUE) private readonly queue: Queue,
    private readonly utility: UtilityService,
    @Inject(AUTOLINK_LOCK) private readonly lock: AutolinkLock,
  ) {}

  async start(body: autolinkStartReq): Promise<Record<string, unknown>> {
    const where = {
      nCaseid: body.nCaseid, nSectionid: body.nSectionid, nBundleid: body.nBundleid ?? null, nBundledetailid: body.nBundledetailid ?? null,
    };
    let scope: Record<string, any> | null;
    try {
      scope = firstRow(await this.db.executeRef('autolink_scope', where));
    } catch {
      return TRY_AGAIN;
    }
    if (!scope) return TRY_AGAIN;
    if (scope['msg'] !== 1) return { msg: -1, value: String(scope['value'] ?? 'Try again') };
    const nTotal = Array.isArray(scope['jFiles']) ? scope['jFiles'].length : 0;
    if (!nTotal) return { msg: -1, value: 'There is no PDF to link here.' };

    const lockOwner = randomUUID();
    const got = await this.lock.acquire(body.nSectionid, lockOwner);
    if (got === 'busy') {
      return { msg: -1, value: 'Auto hyperlink is already running in this section. Wait for it to finish, or see Admin > Processes.' };
    }
    if (got !== 'ok') return TRY_AGAIN;

    const cKinds: AutolinkKinds = body.cKinds ?? 'TE';
    const cScope = scope['cScope'] == null ? null : `${scope['cScope']}${KINDS_LABEL[cKinds]}`;
    const run = await ProcessTracker.start(this.db, {
      kind: 'hyperlink', nCaseid: body.nCaseid, nSectionid: body.nSectionid, nBundleid: body.nBundleid ?? null,
      nBundledetailid: body.nBundledetailid ?? null, cScope, nMasterid: body.nMasterid ?? null,
      nTotal, cStatus: 'waiting', cancellable: true,
    });
    const job: AutolinkJob = { nProcessid: run.id, lockOwner, ...where, nMasterid: body.nMasterid ?? null, cKinds };
    try {
      await this.queue.add('AUTOLINK', job, { attempts: 1, removeOnComplete: true, removeOnFail: true });
    } catch {
      await run.finish({ status: 'failed', message: 'The run could not be queued.' });
      await this.lock.release(body.nSectionid, lockOwner);
      return TRY_AGAIN;
    }
    return { msg: 1, value: 'Auto hyperlink started.', nProcessid: run.id, nTotal, cScope, ...(cKinds === 'TE' ? {} : { cKinds }) };
  }

  /** The queued run (AutolinkProcessor). */
  runJob(job: AutolinkJob) {
    const python = this.config.get<string>('pythonV') || 'python3';
    const script = this.config.get<string>('PY_AUTOLINK')
      || join(dirname(this.config.get<string>('PY_HYPERLINK') || join(process.cwd(), 'assets/pythons/hyperlink/hyperlinking.py')), 'autolink_worker.py');
    const env = buildWorkerEnv((k) => this.config.get<string>(k));
    const log = (m: string) => console.warn(m);
    const runner = new AutolinkRunner({
      db: this.db,
      newWorker: () => spawnAutolinkWorker({ python, script, env, log }),
      lock: this.lock,
      notify: (n) => this.notifyStarter(n),
      lanes: Math.min(8, Math.max(1, Number(this.config.get('AUTOLINK_WORKERS')) || 2)),
      log,
    });
    return runner.run(job);
  }

  /** The end notice goes to the person who ran it only (P6); an automatic run sends none. */
  async notifyStarter(n: AutolinkNotice): Promise<void> {
    if (!n.nMasterid) return;
    const res = await this.db.executeRef('notifications_caseusers', { nCaseid: n.nCaseid }).catch(() => null);
    const rows = (res as { success?: boolean; data?: any[][] } | null)?.success ? ((res as any).data[0] ?? []) : [];
    for (const u of rows) {
      if (u?.nUserid !== n.nMasterid) continue;
      this.utility.emit({
        ...u,
        cTitle: 'Auto hyperlink',
        cMsg: `Auto hyperlink ${n.ok ? 'finished' : 'did not finish'}: ${n.message} | Case no. ${u.cCaseno ?? ''}`.trim(),
        nRefuserid: n.nMasterid,
      }, 'notification');
    }
  }
}
