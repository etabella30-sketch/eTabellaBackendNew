import { Processor, Process, InjectQueue, OnQueueFailed } from '@nestjs/bull';
import { Optional } from '@nestjs/common';
import { Job, Queue } from 'bull';
import { filecopyService } from '../services/filecopy/filecopy.service';
import { OCR_HANDOFF_OPTIONS, UploadOcrJob } from '../services/ocr/ocr-handoff';
import { runDocumentNotification } from '../services/filecopy/document-notification.queue';
import { FILE_COPY_KEEP_FAILED_DAYS, isFinalAttempt } from '../services/filecopy/file-copy-job';
import { LogService } from '@app/global/utility/log/log.service';


@Processor('filecopy-process')
export class FileCopyProcessor {

  constructor(private readonly fileService: filecopyService,
    @InjectQueue('fileocr-process') private readonly fileocrQueue: Queue,
    @Optional() private readonly logService?: LogService) { }

  /**
   * Copies an uploaded file to storage. When OCR was asked for on upload (job.data.ocr, OCR plan item 2f), its start
   * is queued after the copy, because the OCR worker reads the stored copy. The finished copy is saved on the job
   * first, so a retry after a failed queueing does not store the file a second time.
   */
  @Process({ concurrency: 2 })
  async handleCopyFile(job: Job) {
    const { cPath, converttype, nBundledetailid, nUPid } = job.data;
    const ocr: UploadOcrJob | undefined = job.data.ocr;
    if (!job.data.copied) {
      // stored: a replacement put in storage and checked before its document was switched (Safe Replace); the
      // after-copy work still runs, the file is not sent to storage a second time.
      const copied = job.data.stored
        ? await this.fileService.copyFile(cPath, converttype, null, nBundledetailid, null, null, null, nUPid, null, null, false, true)
        : await this.fileService.copyFile(cPath, converttype, null, nBundledetailid, null, null, null, nUPid);
      if (copied !== true) throw new Error('File storage copy failed');
      if (ocr) await job.update({ ...job.data, copied: true });
    }
    if (ocr) await this.fileocrQueue.add(ocr, OCR_HANDOFF_OPTIONS);
  }

  /**
   * Drain only (D4, 2026-12-18). New notifications go to their own queue ('document-notification',
   * DocumentNotificationProcessor). This runs the 'document-notification' jobs that were already waiting, delayed for a
   * retry or active on 'filecopy-process' when this release was deployed, with the same code, so none is lost.
   * Remove it in a later release, once no server's filecopy-process holds such a job (wait, delayed, active, paused);
   * then give handleCopyFile concurrency 4, because Bull adds up the concurrency of a queue's handlers and this one's
   * 2 slots also run copies today. Its job name stays the literal old name on purpose.
   */
  /**
   * BT-4 (2026-12-18): a copy that failed its last try is kept (fileCopyJobOptions) and reported here once, in the
   * upload log and the process's error log, with what is needed to find and retry it. Tries that Bull will retry are
   * not reported. The old notification jobs still draining on this queue are not copies. Never throws.
   */
  @OnQueueFailed()
  onFailed(job: Job, error: Error): void {
    try {
      if (!job || job.name === 'document-notification' || !isFinalAttempt(job)) return;
      const { cPath, nBundledetailid, nUPid } = job.data ?? {};
      const words = `STORAGE-COPY-FAILED: document ${nBundledetailid ?? '?'}, file ${cPath ?? '?'}, upload ${nUPid ?? '?'}, `
        + `after ${job.attemptsMade} tries: ${error?.message ?? error}. `
        + `The copy job is kept for ${FILE_COPY_KEEP_FAILED_DAYS} days (job ${job.id}) so it can be retried.`;
      console.error(words);
      this.logService?.error(words, 'upload/storage-copy');
    } catch {
      // reporting must never break the queue
    }
  }

  @Process({ name: 'document-notification', concurrency: 2 })
  async handleDocumentNotification(job: Job) {
    await runDocumentNotification(this.fileService, job.data);
  }



}
