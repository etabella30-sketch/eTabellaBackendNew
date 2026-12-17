import { Processor, Process } from '@nestjs/bull';
import { Job } from 'bull';
import { LogService } from '@app/global/utility/log/log.service';
import { OcrHandoffService, isUploadOcrJob } from '../services/ocr/ocr-handoff';

/**
 * The 'fileocr-process' queue (OCR plan item 2f, 2026-12-17). A job made by an upload, once its file is in storage,
 * starts a run of the 3.0 OCR worker (OcrHandoffService). It used to put the file on Redis lists for the 2.0 OCR app,
 * which overwrote the original in storage; that app was removed from production on 2026-12-16 and nothing reads the
 * lists.
 *
 * Any other job (the old folder / file OCR routes of this app) starts nothing: OCR of existing documents is started
 * from the Documents screen, which checks the "Run OCR" permission.
 */
@Processor('fileocr-process')
export class OcrProcessor {
  constructor(private readonly handoff: OcrHandoffService, private readonly logService: LogService) { }

  @Process({ concurrency: 4 })
  async handleOCR(job: Job): Promise<void> {
    if (!isUploadOcrJob(job.data)) {
      this.logService.error(`OCR request for ${job.data?.nBundledetailid ?? 'unknown file'} not started: only uploads start OCR here; use OCR in Documents`, 'upload/ocr');
      return;
    }
    await this.handoff.start(job.data);
  }
}
