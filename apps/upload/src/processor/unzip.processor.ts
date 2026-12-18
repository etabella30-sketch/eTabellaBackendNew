import { Processor, Process, OnQueueFailed } from '@nestjs/bull';
import { Job } from 'bull';
import { UpdatefileinfoService } from '../services/updatefileinfo/updatefileinfo.service';
import { jobDetail } from '../interfaces/unzip.interface';
// import { ZipService } from '../services/zip/zip.service';
import { UtilityService } from '../services/utility/utility.service';
import { Inject, OnApplicationShutdown, Optional } from '@nestjs/common';
import { ModuleRef, REQUEST } from '@nestjs/core';
import { ZipService } from '../services/zip/zip.service';
import { LogService } from '@app/global/utility/log/log.service';
import * as fs from 'fs/promises';
import { UploadRunsService } from '../services/upload-runs/upload-runs.service';
import { ZipCounts, track, zipFailWords } from '../services/upload-runs/upload-runs';
import { ConfigService } from '@nestjs/config';
import { formatCount, isZipStopped, zipStops, ZipStopped } from '../services/zip/zip-limits';
import { UploadRecordsService } from '../services/upload-records/upload-records.service';
import { unpackCancelledStop } from '../services/upload-records/zip-records';
import { ocrQuality } from '../services/ocr/ocr-quality';
import { zipDuplicates } from '../services/zip/zip-duplicates';
import { UNZIP_QUEUE, UNZIP_STALL_WORDS, isStallLimit } from '../services/zip/unzip-queue';
import { clearEntryProgress, entryProgressStore, overlayEntryProgress, saveEntryProgress } from '../services/zip/zip-entry-checkpoint';


@Processor(UNZIP_QUEUE)
export class UnzipProcessor implements OnApplicationShutdown {
  start: Date = new Date();
  end: Date;
  // private readonly logApp: string = 'upload';
  constructor(private readonly fileInfo: UpdatefileinfoService,
    //  private readonly zip: ZipService, 
    // @Inject(REQUEST) private readonly zipServiceFactory: () => ZipService,
    private readonly utility: UtilityService, private readonly moduleRef: ModuleRef
    , private readonly logService: LogService,
    private readonly config: ConfigService,
    // Admin > Processes: the ZIP's unpacking is the progress of its upload batch's run (upload plan 2026-12-17, D4).
    @Optional() private readonly runs?: UploadRunsService,
    // Upload records (2026-12-17, UPLOAD_RECORDS_ENABLED): absent or off, nothing below changes.
    @Optional() private readonly records?: UploadRecordsService,
  ) {
  }

  onApplicationShutdown(signal?: string) {
    console.log(`Shutting down unzip processor on signal: ${signal}`);
    // Close any open resources or perform other cleanup tasks
    try {
      // if (zipService.zipFile) {
      //   zipService.zipFile.close();
      // }
    } catch (error) {
      console.log('Error closing zip file', error);
    }
    // zipService.clearLogAction();
  }

  /**
   * BT-1 (big tests 2026-12-18): Bull fails a job that stalled more often than the queue allows (UNZIP_QUEUE_OPTIONS)
   * without running handleUnzip's catch, so the unpack is closed here as failed: the job row, the page and
   * Admin > Processes hear why. Every other failure was handled inside handleUnzip. Never throws.
   */
  @OnQueueFailed()
  async onFailed(job: Job, error: unknown): Promise<void> {
    if (!isStallLimit(error)) return;
    const { nJobid, nUPid, identifier } = job?.data ?? {};
    if (!nJobid) return;
    let detail: Partial<jobDetail> = {};
    try { detail = (await this.fileInfo.getJobDetail(nJobid)) ?? {}; } catch (_) {}
    try { await this.fileInfo.jobFailed(nJobid); } catch (_) {}
    try {
      this.logService.error(`ZIP-STALLED : identifier: ${identifier}, ${nJobid}, nMasterid: ${detail.nUserid} ${UNZIP_STALL_WORDS}`,
        `upload/${nUPid}/${identifier}`);
    } catch (_) {}
    try {
      this.utility.emit({ event: 'ZIP-FAILED', data: {
        identifier: detail.identifier || identifier, nJobid, nMasterid: detail.nUserid,
        code: 'stalled', message: UNZIP_STALL_WORDS,
      } });
    } catch (_) {}
    track(() => this.runs?.zipFinished(nUPid, identifier, false, UNZIP_STALL_WORDS, undefined));
  }

  @Process({ concurrency: 5 })
  async handleUnzip(job: Job) {


    const zipService = await this.moduleRef.create(ZipService);
    // const zipService = this.zipServiceFactory();
    const { nJobid, identifier, nUPid, nUDid } = job.data;
    // Admin > Processes: the unpacking progress is the progress of the upload batch's run.
    let lastCounts: ZipCounts | undefined;
    zipService.onReport = (counts: ZipCounts) => {
      lastCounts = counts;
      track(() => this.runs?.zipProgress(nUPid, identifier, counts));
    };

    this.logService.info(`Unzipping job... ${nJobid}`, `upload/${nUPid}/${identifier}`);
    console.log('Unzipping job...', nJobid);
    const jobDetail: jobDetail = await this.fileInfo.getJobDetail(nJobid); // Unzip the file
    jobDetail.nUPid = nUPid;
    jobDetail.nUDid = nUDid;
    // D5 (2026-12-18): OCR on/off is this upload's, from this job, when the job names it. The JobMaster row may be an
    // earlier upload's: et_upload_unzip reuses the row of the same path and never updates its bIsocr. A job queued by an
    // older server names none: the row decides, as before. A retry or re-run keeps the job's own value.
    if (typeof job.data.bIsocr === 'boolean') jobDetail.bIsocr = job.data.bIsocr;
    // Quick OCR (2026-12-17): the upload's OCR quality rides in this job; only 'quick' is kept (else Standard).
    jobDetail.cOcrquality = ocrQuality(job.data.cOcrquality);
    // ZIP duplicates (2026-12-17): the upload's answer for files of an existing name ('keep' unless 'skip').
    jobDetail.cDuplicates = zipDuplicates(job.data.cDuplicates);
    // BT-2: per-entry progress beside the job (null for a job without a queue client: the whole list is saved).
    const entryStore = entryProgressStore(job);
    try {
      // Upload records on: a ZIP whose unpacking was cancelled (Cancel remaining upload) does not start.
      if (this.records?.enabled && await zipService.zipRecords(jobDetail).isCancelled()) throw unpackCancelledStop();

      this.utility.emit({ event: 'ZIP-DETAIL', data: { identifier: jobDetail.identifier, nJobid, nMasterid: jobDetail.nUserid } });
      try {
        this.logService.info(`ZIP-DETAIL identifier: ${jobDetail.identifier}, ${nJobid}, nMasterid: ${jobDetail.nUserid}`, `upload/${nUPid}/${identifier}`)
      } catch (error) {

      }
      console.log('Open zip file', new Date());
      const ResFromOpenZip = await zipService.openZipFile(jobDetail.cPath); // open the zip file
      if (!ResFromOpenZip) {
        try {
          this.sendNotification(jobDetail, false);
          this.logService.error(`ZIP-OPEN-FAILED : identifier: ${jobDetail.identifier}, ${nJobid}, nMasterid: ${jobDetail.nUserid}`, `upload/${nUPid}/${identifier}`)
        } catch (error) {
        }
        this.utility.emit({ event: 'ZIP-OPEN-FAILED', data: { identifier: jobDetail.identifier, nJobid, nMasterid: jobDetail.nUserid } });

        console.log('Error opening zip file'); // log error
        throw new Error('ZIP archive could not be opened');
      }

      console.log('Read zip file', new Date());
      try {
        zipService.files = await zipService.readFiles(jobDetail); // read file entries  
      } catch (error) {
        if (isZipStopped(error)) throw error; // over a limit: handled below, not a read failure

        try {
          this.sendNotification(jobDetail, false);
          this.logService.error(`ZIP-READ-failed : identifier: ${jobDetail.identifier}, ${nJobid}, nMasterid: ${jobDetail.nUserid}`, `upload/${nUPid}/${identifier}`)
        } catch (error) {
        }
        throw error;
      }


      try {
        this.logService.info(`ZIP-READ-SUCCESS : identifier: ${jobDetail.identifier}, ${nJobid}, nMasterid: ${jobDetail.nUserid}`, `upload/${nUPid}/${identifier}`)
      } catch (error) {
      }
      this.utility.emit({ event: 'ZIP-READ-SUCCESS', data: { identifier: jobDetail.identifier, nJobid, nMasterid: jobDetail.nUserid } });

      console.log('Read zip file', zipService.files.length);

      await zipService.formateData(zipService.files); // format the data

      try {
        this.logService.info(`ZIP-FORMATE-SUCCESS : identifier: ${jobDetail.identifier}, ${nJobid}, nMasterid: ${jobDetail.nUserid}`, `upload/${nUPid}/${identifier}`)
      } catch (error) {
      }
      this.utility.emit({ event: 'ZIP-FORMATE-SUCCESS', data: { identifier: jobDetail.identifier, nJobid, nMasterid: jobDetail.nUserid } });
      console.log('Zip result length', zipService.result.length);

      if (!zipService.result.length && zipService.rejected.length) {
        throw zipStops.nothingToUnpack(zipService.rejected.length);
      }
      if (!zipService.result.length) {
        try {
          this.logService.error(`ZIP-NO-FORMATES : identifier: ${jobDetail.identifier}, ${nJobid}, nMasterid: ${jobDetail.nUserid}`, `upload/${nUPid}/${identifier}`)
        } catch (error) {
        }
        this.utility.emit({ event: 'ZIP-NO-FORMATES', data: { identifier: jobDetail.identifier, nJobid, nMasterid: jobDetail.nUserid } });
        console.log('No files found in zip result'); // no files in zip; process complete;
        throw new Error('ZIP archive contains no supported entries');
      }

      // Bundle/resource creation runs once. Bull retries keep the same IDs and converted
      // per-entry paths, rather than creating another set of document rows.
      const savedExtraction = job.data.zipExtraction;
      let responce: any[];
      // Entry workers run concurrently; serialize immutable Redis snapshots so an older
      // checkpoint cannot overwrite a later resource ID or completed-entry state.
      // BT-2 (2026-12-18): a step of one entry (checkpoint(item)) saves only that entry, beside the job
      // (zip-entry-checkpoint.ts); the whole list is written when the documents are created or resumed.
      let checkpointTail: Promise<void> = Promise.resolve();
      const checkpoint = (item?: any): Promise<void> => {
        if (item && entryStore) {
          return saveEntryProgress(entryStore, item).then(saved => saved ? undefined : wholeList());
        }
        return wholeList();
      };
      const wholeList = (): Promise<void> => {
        const snapshot = JSON.parse(JSON.stringify({
          ...job.data, zipExtraction: { nJobid, items: responce },
        }));
        const update = checkpointTail.then(() => job.update(snapshot));
        checkpointTail = update.catch(() => undefined);
        return update;
      };
      let savedItems = Array.isArray(savedExtraction?.items) ? savedExtraction.items : null;
      // A retry: each entry's newer progress, saved beside the job, replaces the job's whole-list copy.
      if (savedItems && savedExtraction.nJobid === nJobid && entryStore) savedItems = await overlayEntryProgress(entryStore, savedItems);
      if (savedExtraction?.nJobid === nJobid && savedItems
          && await this.fileInfo.validateZipExtraction(jobDetail, savedItems)) {
        responce = savedItems;
        for (const item of responce) item._zipExtractionPath ||= item.cSavepath;
        await checkpoint();
      } else {
        // A new unpack starts with no per-entry progress from an earlier try.
        await clearEntryProgress(entryStore);
        // A failed first checkpoint rolls back the document creation. A snapshot written
        // immediately before a process stop is accepted only if its resources committed.
        responce = await this.fileInfo.saveBundleWithCheckpoint(jobDetail, zipService.result, async rows => {
          responce = rows;
          for (const item of responce) item._zipExtractionPath ||= item.cSavepath;
          await checkpoint();
        });
      }

      try {
        this.logService.info(`ZIP-BUNDLE-SAVE : identifier: ${jobDetail.identifier}, ${nJobid}, nMasterid: ${jobDetail.nUserid}`, `upload/${nUPid}/${identifier}`)
      } catch (error) {
      }
      this.utility.emit({ event: 'ZIP-BUNDLE-SAVE', data: { identifier: jobDetail.identifier, nJobid, nMasterid: jobDetail.nUserid } });

      zipService.totalTasks = responce.length + zipService.rejected.length;
      zipService.sendReport(jobDetail)


      try {
        this.logService.info(`Files found in zip : identifier: ${jobDetail.identifier}, ${nJobid}, nMasterid: ${jobDetail.nUserid} length : ${responce.length}`, `upload/${nUPid}/${identifier}`)
      } catch (error) {
      }
      console.log('Files found in zip:', responce.length); // log number of files found
      // Process each file
      let resOfExtraction = await zipService.extrationIndividual(jobDetail, responce, checkpoint); // move files to destination
      if (!resOfExtraction) {

        try {
          this.logService.error(`failed at extraction : identifier: ${jobDetail.identifier}, ${nJobid}, nMasterid: ${jobDetail.nUserid}  no extraition found`, `upload/${nUPid}/${identifier}`)
        } catch (error) {
        }
        console.log('failed at extraction'); // no files in zip; process complete;
        throw new Error('ZIP entries could not be extracted');
      }


      try {
        zipService.zipFile.close();
      } catch (error) {

      }
      await zipService.saveFinal(nJobid, jobDetail, true);
      zipService.recordOutcome(jobDetail);




      console.log('All files extracted successfully!', this.start, this.end = new Date(), zipService.movedFiles.length); // log success
      try {
        this.logService.info(`All files extracted successfully : identifier: ${jobDetail.identifier}, ${nJobid}, nMasterid: ${jobDetail.nUserid}`, `upload/${nUPid}/${identifier}`)
      } catch (error) {
      }



      zipService.sendReport(jobDetail, true);
      await clearEntryProgress(entryStore);
      this.utility.emit({ event: 'ZIP-COMPLETE', data: { identifier: jobDetail.identifier, nJobid, nMasterid: jobDetail.nUserid } });
      track(() => this.runs?.zipFinished(nUPid, identifier, true, undefined,
        { total: zipService.totalTasks, done: zipService.totalTasks, failed: 0 }));

      this.sendNotification(jobDetail, true);
      const zippath = `${this.config.get('ASSETS')}${jobDetail.cPath}`

      try {
        // Delete the file asynchronously
        await fs.unlink(zippath);
        this.logService.info(`Successfully deleted file: ${zippath}`, `upload/${nUPid}/${identifier}`);
      } catch (error) {
        // Log any errors encountered during deletion
        if (error.code === 'ENOENT') {
          // Handle the case where the file doesn't exist
          this.logService.info(`File not found, skipping deletion: ${zippath}`, `upload/${nUPid}/${identifier}`);
        } else {
          // Log other errors
          this.logService.error(`Error deleting file: ${zippath}`, `upload/${nUPid}/${identifier}`);
        }
      }
    } catch (error) {
      if (isZipStopped(error)) {
        // Over a limit: final, so not handed back to Bull for another try.
        const stoppedWith = await this.stopUnpacking(zipService, jobDetail, nJobid, error);
        await clearEntryProgress(entryStore); // final: no retry will read it
        // Admin > Processes: the stop is final, so the batch's run hears it now with the same words as the page.
        track(() => this.runs?.zipFinished(nUPid, identifier, false, stoppedWith, lastCounts));
        return;
      }
      this.sendNotification(jobDetail, false);
      try {
        this.logService.error(`ZIP-FAILED : identifier: ${jobDetail.identifier}, ${nJobid}, nMasterid: ${jobDetail.nUserid} ${error.message}`, `upload/${nUPid}/${identifier}`)
      } catch (error) {
      }
      this.utility.emit({ event: 'ZIP-FAILED', data: { identifier: jobDetail.identifier, nJobid, nMasterid: jobDetail.nUserid } });
      zipService.recordFlush(jobDetail);
      console.log('error at final ', error); // log error
      // Reject to Bull so storage/notification admission failures retry with the saved IDs.
      // Keep the archive until every entry has succeeded.
      try { zipService.zipFile?.close(); } catch (_) {}
      if (job.attemptsMade + 1 >= Number(job.opts?.attempts ?? 1)) {
        try { await zipService.failedTask(nJobid, jobDetail); } catch (_) {}
        track(() => this.runs?.zipFinished(nUPid, identifier, false, zipFailWords(error?.message), lastCounts));
      }
      throw error;
    }



  }



  /**
   * The ZIP passed a limit (PLAN section 8): unpacking has stopped for good. Documents already saved
   * stay and get their final details; the job is marked failed; the page is told why, with counts.
   * The archive is kept, as after any failed ZIP. Throws (so Bull tries again) only when this
   * outcome itself cannot be saved.
   */
  private async stopUnpacking(zipService: ZipService, jobDetail: jobDetail, nJobid: string, reason: ZipStopped): Promise<string> {
    const where = `upload/${jobDetail.nUPid}/${jobDetail.identifier}`;
    try { zipService.zipFile?.close(); } catch (_) {}
    zipService.clearLogAction();
    await zipService.saveFinal(nJobid, jobDetail, false);
    const failed = await this.fileInfo.jobFailed(nJobid);
    if (failed?.msg === -1) throw new Error('ZIP stop could not be saved');

    const { total, completed, failed: failedEntries } = zipService.progress();
    const notUnpacked = Math.max(0, total - completed - failedEntries);
    const message = completed || notUnpacked
      ? `${reason.message} ${formatCount(completed)} files were saved and stay in the case; ${formatCount(notUnpacked)} were not unpacked.`
      : reason.message;
    try {
      this.logService.error(`ZIP-STOPPED ${reason.code} : identifier: ${jobDetail.identifier}, ${nJobid}, nMasterid: ${jobDetail.nUserid} ${message}`, where);
    } catch (error) {
    }
    zipService.sendReport(jobDetail, true);
    zipService.recordOutcome(jobDetail, reason);
    this.utility.emit({ event: 'ZIP-FAILED', data: {
      identifier: jobDetail.identifier, nJobid, nMasterid: jobDetail.nUserid,
      code: reason.code, message, saved: completed, failed: failedEntries, notUnpacked,
      failures: zipService.failures.slice(0, 100),
    } });
    return message;
  }


  async sendNotification(jobDetail, status: boolean) {
    // try {
    //   const users = await this.utility.getUploadUser(jobDetail.nUPid);
    //   if (users?.length) {
    //     users.forEach(a => {
    //       a.cTitle = `Zip extract ${status ? 'successful' : 'Failed'}`
    //       a.cMsg = `${jobDetail.cName} extract ${status ? 'successful' : 'Failed'}`
    //       a.nRefuserid = jobDetail.nUserid;
    //       this.utility.emit(a, `notification`);
    //     })
    //   }
    // } catch (error) {
    //   console.log(error);
    // }
  }



}
