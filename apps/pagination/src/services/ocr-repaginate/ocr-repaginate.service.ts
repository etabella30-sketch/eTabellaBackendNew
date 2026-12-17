import { DbService } from '@app/global/db/pg/db.service';
import { LogService } from '@app/global/utility/log/log.service';
import { InjectQueue } from '@nestjs/bull';
import { Injectable, OnModuleDestroy, OnModuleInit } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { Queue } from 'bull';

/** The options every pagination route gives its queue job (PaginationdataService). */
export const REPAGINATE_JOB_OPTIONS = { removeOnComplete: true, removeOnFail: true, timeout: 1000 * 60 * 60 * 1, attempts: 3, backoff: 1000 * 60 * 5 };

const PER_ROUND = 20;
const ERROR_LOG_EVERY_MS = 10 * 60 * 1000;

/**
 * OCR 2026-12-16, decision D11 (a): a file OCR'd after it was paginated gets its stamp again, on top of the new
 * searchable copy. The database builds the one-file pagination task from the file's own saved numbers and style
 * (et_ocr3_repaginate_next: Paginationtask + PTaskDetail + UserLog, as et_pagination_section_filedata does); this
 * runner puts it on the pagination queue exactly as the user-started routes do and reports back
 * (et_ocr3_repaginate_done). PaginateService then stamps the OCR copy and keeps it (applyOcrVersion).
 * Polls every OCR_REPAGINATE_POLL_MS (default 30000; 0 = off). Never throws.
 */
@Injectable()
export class OcrRepaginateService implements OnModuleInit, OnModuleDestroy {
  private readonly logApp = 'pagination/ocr-repaginate';
  private timer: ReturnType<typeof setInterval> | null = null;
  private busy = false;
  private lastErrorAt = 0;

  constructor(
    private readonly db: DbService,
    @InjectQueue('pagination-queue') private readonly queue: Queue,
    private readonly logService: LogService,
    private readonly config: ConfigService,
  ) {}

  onModuleInit(): void {
    const raw = this.config.get('OCR_REPAGINATE_POLL_MS');
    const every = raw === undefined || raw === null || raw === '' ? 30000 : Number(raw);
    if (!Number.isFinite(every) || every <= 0) return;
    this.timer = setInterval(() => void this.tick(), Math.max(every, 1000));
  }

  onModuleDestroy(): void {
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
  }

  /** One round: hands up to 20 waiting files to the pagination queue. Answers how many were queued. */
  async tick(): Promise<number> {
    if (this.busy) return 0;
    this.busy = true;
    let queued = 0;
    try {
      for (let i = 0; i < PER_ROUND; i++) {
        const row = await this.next();
        if (!row) break;
        try {
          await this.queue.add('PAGINATION', {
            res: { jsonData: row['jsonData'], nCaseid: row['nCaseid'], nPtaskid: row['nPtaskid'], jUsers: row['jUsers'], nLogid: row['nLogid'] },
            body: { nMasterid: row['nMasterid'], nCaseid: row['nCaseid'] },
          }, REPAGINATE_JOB_OPTIONS);
          await this.done({ nJobid: row['nJobid'], cResult: 'done' });
          queued++;
        } catch (error) {
          await this.done({ nJobid: row['nJobid'], cResult: 'failed', cError: `Pagination could not be queued: ${error?.message ?? error}` });
        }
      }
    } finally {
      this.busy = false;
    }
    return queued;
  }

  private async next(): Promise<Record<string, any> | null> {
    try {
      const res = await this.db.executeRef('ocr3_repaginate_next', {});
      if (!res?.success) throw new Error(res?.error || 'no answer');
      const row = res.data?.[0]?.[0];
      return Number(row?.msg) === 1 ? row : null;
    } catch (error) {
      this.logError(`Could not read files waiting for pagination after OCR: ${error?.message ?? error}`);
      return null;
    }
  }

  private async done(params: Record<string, unknown>): Promise<void> {
    try {
      const res = await this.db.executeRef('ocr3_repaginate_done', params);
      if (!res?.success) throw new Error(res?.error || 'no answer');
    } catch (error) {
      this.logError(`Could not record pagination after OCR for job ${params['nJobid']}: ${error?.message ?? error}`);
    }
  }

  private logError(message: string): void {
    const now = Date.now();
    if (now - this.lastErrorAt < ERROR_LOG_EVERY_MS) return;
    this.lastErrorAt = now;
    this.logService.error(message, this.logApp);
  }
}
