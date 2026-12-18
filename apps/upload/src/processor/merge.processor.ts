import { createReadStream, createWriteStream, promises as fsPromises } from 'fs';
import { join, resolve } from 'path';
import { Processor, Process, InjectQueue } from '@nestjs/bull';
import { Job, Queue } from 'bull';
import { UploadService } from '../upload.service';
import { VerifypdfService } from '../services/verifypdf/verifypdf.service';
import { UpdatefileinfoService } from '../services/updatefileinfo/updatefileinfo.service';
import { FilesystemService } from '@app/global/utility/filesystem/filesystem.service';
import { ConfigService } from '@nestjs/config';
import { FileValidateResponse } from '../interfaces/chunk.interface';
import { saveFileInfoReq, startJob } from '../interfaces/upload.interface';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { UtilityService } from '../services/utility/utility.service';
import { LogService } from '@app/global/utility/log/log.service';
import { chunkDirFor, resolveUploadDocPath } from '../utility/upload-paths';
import { uploadOcrJob } from '../services/ocr/ocr-handoff';
import { ocrOnField, ocrQualityField } from '../services/ocr/ocr-quality';
import { zipDuplicatesField } from '../services/zip/zip-duplicates';
import { filecopyService } from '../services/filecopy/filecopy.service';
import { isReplaceTarget } from '@app/global/utility/module-permission/case-keys';
import { Optional } from '@nestjs/common';
import { UploadRunsService } from '../services/upload-runs/upload-runs.service';
import { track } from '../services/upload-runs/upload-runs';
import { UploadRecordsService } from '../services/upload-records/upload-records.service';
import { fileCopyJobOptions } from '../services/filecopy/file-copy-job';

@Processor('file-merge')
export class MergeProcessor {
  private readonly logApp: string = 'upload';
  constructor(
    private readonly upld: UploadService,
    private readonly fileVerificationService: VerifypdfService,
    private filesystemService: FilesystemService,
    private config: ConfigService,
    private readonly fileInfo: UpdatefileinfoService, private readonly rds: RedisDbService,
    private readonly logService: LogService,
    // @InjectQueue('file-merge') private fileMergeQueue: Queue,
    @InjectQueue('unzip-process') private UnzipQueue: Queue,
    private readonly utility: UtilityService,
    @InjectQueue('filecopy-process') private fileCopyQueue: Queue,
    @InjectQueue('snap-process') private snapQueue: Queue,
    @InjectQueue('fileocr-process') private fileocrQueue: Queue,
    @InjectQueue('convert') private convertQueue: Queue,
    @InjectQueue('convert-email') private convertEmailQueue: Queue,
    @InjectQueue('delete-files') private fileDeleteQueue: Queue,
    private readonly filecopy: filecopyService,
    // Admin > Processes: one run per upload batch (upload plan 2026-12-17, D4); optional so older wiring works.
    @Optional() private readonly runs?: UploadRunsService,
    // private readonly fileMergeQueue: Queue<any>,
    // Upload records (2026-12-17, UPLOAD_RECORDS_ENABLED): absent or off, nothing below changes.
    @Optional() private readonly records?: UploadRecordsService,
  ) {

    this.setupQueueListeners();
  }

  private setupQueueListeners() {

    // this.fileMergeQueue.on('completed', (job, result) => {
    //   console.log(`ACTIVE JOB FOR COMPLETE ${job.id} completed. Result: ${JSON.stringify(result)}`);
    // });

    // this.fileMergeQueue.on('failed', (job, err) => {
    //   console.log(`ACTIVE JOB FOR FAILED ${job.id} failed. Error: ${err.message}`);
    // });

    // this.fileMergeQueue.on('active', (job) => {
    //   console.log(`ACTIVE JOB FOR ACTIVE ${job.id} started processing.`);
    // });


    // this.fileMergeQueue.on('drained', () => {
    //   console.log('\n\r\n\rQueue has been drained. All jobs completed.');
    //   // Perform any necessary actions or cleanup here
    // });
  }

  @Process({ concurrency: 2 }) //
  async handleMerge(job: Job) {

    // console.log('JOB MERGE FOR DOC : ', job.data.identifier);
    const nUPid = job.data.nUPid;
    this.logService.info(`Final process start`, `upload/${nUPid}/${job.data.identifier}`)
    let mergeSuccess = true;
    const { identifier, totalChunks, nCaseid, filetype, name, nUDid } = job.data;
    // Admin > Processes names the file as the user knows it.
    const shownName = job.data.cFilename || `${name}.${filetype}`;
    const dirPath = `${this.upld.docPath}/case${nCaseid}`;
    const dirFile = `${dirPath}/${name}.${filetype}`;
    // The chunk folder removed below must sit inside the chunk root, and the document path (made,
    // verified, stored and later passed to s3cmd) must be `doc/case<id>/<name>.<type>` under <ASSETS>/doc.
    const chunksPath = chunkDirFor(identifier);
    const outputPath = resolveUploadDocPath(this.config.get('ASSETS'), dirFile, nCaseid);
    if (!chunksPath || !outputPath) {
      this.logService.error(`MERGING-FAILED : unsafe upload identifier or path`, `upload`);
      this.utility.emit({ event: 'MERGING-FAILED', data: { identifier, nMasterid: job.data.nMasterid } });
      track(() => this.runs?.fileFailed(nUPid, identifier, 'The file name or path is not safe.', { name: shownName }));
      return;
    }
    // Upload records on: a file cancelled (Cancel remaining upload) or expired (the cleaner) is not saved. Its parts stay
    // for the cleaner; the page is told. The job completes, so the batch count still closes.
    const ended = this.records?.enabled ? await this.records.endedStatus(nUDid) : null;
    if (ended) {
      const reason = ended === 'X' ? 'CANCELLED' : 'EXPIRED';
      this.logService.info(`Not saved: the upload file ${nUDid} was ${reason.toLowerCase()}`, `upload/${nUPid}/${identifier}`);
      this.utility.emit({ event: 'FILE-INSERT-FAILED', data: { identifier, nMasterid: job.data.nMasterid, msg: -1, reason } });
      return;
    }
    await this.filesystemService.createDirectoryHierarchy(dirPath);

    /*  const writeStream = createWriteStream(outputPath);
      // Sequentially add chunks to the write stream
      for (let i = 0; i < totalChunks; i++) {
        // console.log('Merging chunks...', i);
        const chunkPath = join(chunksPath, `${i}`);
        try {
          await new Promise<void>((resolve, reject) => {
            const readStream = createReadStream(chunkPath);
            readStream.on('error', (error) => {
  
              try {
                this.logService.error(`error reading chunk : nUDid=${nUDid} ${identifier} : ${JSON.stringify(error)}`, this.logApp)
              } catch (error) {
                this.logService.error(`error reading chunk : nUDid=${nUDid}  ${identifier} `, this.logApp)
              }
              console.error('Error reading chunk:', error);
              writeStream.destroy();
              reject(error);
            });
            readStream.pipe(writeStream, { end: false });
            readStream.on('end', () => {
              resolve();
            });
          });
        } catch (error) {
          mergeSuccess = false;
  
          try {
            this.logService.error(`MERGING-FAILED : nUDid=${nUDid} ${identifier} : ${JSON.stringify(error)}`, this.logApp)
          } catch (error) {
          }
          this.utility.emit({ event: 'MERGING-FAILED', data: { identifier, nMasterid: job.data.nMasterid } });
        }
      }*/

    /*writeStream.on('error', (error) => {

      try {
        this.logService.error(`MERGING-FAILED  Error writing file : nUDid=${nUDid} ${identifier} : ${JSON.stringify(error)}`, this.logApp)
      } catch (error) {
      }
      mergeSuccess = false;
      console.error('Error writing file:', error);
      this.utility.emit({ event: 'MERGING-FAILED', data: { identifier, nMasterid: job.data.nMasterid } });
    });*/

    if (!mergeSuccess) {
      /*writeStream.destroy();*/
      await this.deleteChunks(chunksPath, identifier);
      return;
    }

    /*   writeStream.on('finish', async () => {*/

    try {
      this.logService.info(`file merged  : nUDid=${nUDid}`, `upload/${nUPid}/${job.data.identifier}`)
    } catch (error) {
    }
    this.utility.emit({ event: 'FILE-MERGED', data: { identifier, nMasterid: job.data.nMasterid } });
    if (filetype.toUpperCase() === 'ZIP') {


      // console.log('File is a ZIP, skipping verification.');

      const jobObj: startJob = {
        nUDid: nUDid,
        nMasterid: job.data.nMasterid,
        cPath: dirFile,
        nCaseid: job.data.nCaseid,
        nSectionid: job.data.nSectionid,
        nBundleid: job.data.nBundleid,
        identifier: identifier,
        bIsconvert: job.data.bIsconvert,
        converttype: job.data.converttype,
        bIsocr: job.data.bIsocr,
        nOcrtype: job.data.nOcrtype
      }

      let res = await this.fileInfo.jobStart(jobObj)
      if (res.msg == 1) {

        try {
          this.logService.info(`zip process : nUDid=${nUDid} nJobid=${res.nJobid}`, `upload/${nUPid}/${job.data.identifier}`)
        } catch (error) {
        }
        this.utility.emit({ event: 'ZIP-PROCESS', data: { identifier, nMasterid: job.data.nMasterid, nJobid: res.nJobid } });
        track(() => this.runs?.zipQueued(nUPid, identifier, shownName));
        this.recordZipAccepted(job.data, dirFile, res.nJobid);
        // Quick OCR (2026-12-17): the OCR quality rides in the unpacking job (Quick only; Standard adds nothing).
        // ZIP duplicates (2026-12-17): Skip rides in the unpacking job too (keep adds nothing).
        // D5 (2026-12-18): OCR on/off rides in it as well: et_upload_unzip may have reused an earlier upload's JobMaster row.
        await this.UnzipQueue.add({ nJobid: res.nJobid, identifier: job.data.identifier, nUPid, nUDid, ...ocrOnField(job.data.bIsocr), ...ocrQualityField(job.data.cOcrquality), ...zipDuplicatesField(job.data.cDuplicates) }, { removeOnComplete: true, removeOnFail: false, timeout: 1000 * 60 * 60 * 24, attempts: 3, backoff: 1000 * 60 * 5 });
      } else {

        try {
          this.logService.error(`zip failed : nUDid=${nUDid}`, `upload/${nUPid}/${job.data.identifier}`)
        } catch (error) {
        }

        this.utility.emit({ event: 'ZIP-FAILED', data: { identifier, nMasterid: job.data.nMasterid } });
        track(() => this.runs?.fileFailed(nUPid, identifier, 'The ZIP could not be prepared for unpacking.', { name: shownName }));
        this.recordFailed(job.data, 'unpack_start', res?.value ?? 'The ZIP could not be accepted for unpacking.', null);
      }

      await this.deleteChunks(chunksPath, identifier);

      return;
    }

    // console.log('All chunks merged, now verifying...');
    const verificationResult: FileValidateResponse = await this.fileVerificationService.verifyFile(outputPath);
    // console.log('Verification complete:', verificationResult);
    this.utility.emit({ event: 'VERIFY-CPOMPLETE', data: { identifier, nMasterid: job.data.nMasterid } });

    try {
      this.logService.info(`VERIFY-CPOMPLETE : nUDid=${nUDid}`, `upload/${nUPid}/${job.data.identifier}`)
    } catch (error) {
    }


    const fileInfo: saveFileInfoReq = {
      nUDid: nUDid,
      nMasterid: job.data.nMasterid,
      cFilename: job.data.cFilename,
      nSectionid: job.data.nSectionid,
      nBundleid: job.data.nBundleid,
      nBundledetailid: job.data.nBundledetailid,
      cFiletype: filetype,
      isValidate: verificationResult.isValidate ? verificationResult.isValidate : false,
      cPath: dirFile,
      cFilesize: job.data.filesize.toString(),
      nPagerotation: verificationResult.pagerotation,
      cPage: `1-${verificationResult.totalpages}`,
      bisTranscript: (job.data.bisTranscript ? job.data.bisTranscript : false),
    };

    // console.log('\n\r\n\r Update file info', fileInfo)

    // OCR plan item 2f: a PDF with OCR ticked is stored like any other PDF (it used to wait, unstored, for the 2.0
    // OCR app). Its OCR start rides on the copy job, which queues it once the stored copy exists.
    const ocrPdf = !!job.data.bIsocr && /\.(pdf)$/i.test(dirFile);
    const storesOriginal = ocrPdf || !job.data.bIsconvert || job.data.converttype != 'C';
    // Safe Replace (upload redesign Phase 1, P0-F1 / G7): when this file replaces an existing document and its
    // original is the stored file, it is put in storage and checked BEFORE the document is switched to it. If that
    // fails, the document is left exactly as it was and the upload is reported failed.
    const storedBeforeSwitch = isReplaceTarget(job.data.nBundledetailid) && storesOriginal;
    if (storedBeforeSwitch && !(await this.storeReplacement(dirFile))) {
      this.logService.error(`REPLACE-NOT-STORED : nUDid=${nUDid}: the replacement could not be stored; document ${job.data.nBundledetailid} left unchanged`, `upload/${nUPid}/${job.data.identifier}`);
      this.utility.emit({ event: 'FILE-INSERT-FAILED', data: { identifier, nMasterid: job.data.nMasterid, msg: -1, reason: 'REPLACE-NOT-STORED' } });
      track(() => this.runs?.fileFailed(nUPid, identifier, 'The replacement could not be stored. The document was left as it was.', { name: shownName }));
      this.recordFailed(job.data, 'replace', 'The replacement could not be stored; the document was left unchanged.', job.data.nBundledetailid);
      await this.deleteChunks(chunksPath, identifier);
      return;
    }

    let res = await this.fileInfo.updateFileInfo(fileInfo)
    let isComplete = false;
    this.logService.info(`File update info ${JSON.stringify(res)}  bIsconvert:${job.data.bIsconvert} ,converttype:${job.data.converttype} ,bIsocr:${job.data.bIsocr}`, `upload/${nUPid}/${job.data.identifier}`);
    if (res.msg == 1) {
      isComplete = true;
      track(() => this.runs?.fileStored(nUPid, identifier, shownName));
      this.recordSaved(job.data, dirFile, res, storesOriginal);
      // Safe Replace (G7): the earlier file of a replaced document is never deleted here (it used to be removed from
      // disk and storage at once, before the new file was stored). It stays in storage as an earlier version.
      if (res && res['cOldpath'] && res['cOldpath'] != '') {
        this.logService.info(`Replaced document ${res.nBundledetailid}: kept earlier file ${res['cOldpath']} (nUDid=${nUDid})`, `upload/${nUPid}/${job.data.identifier}`);
      }
      // success responce
      try {
        if (!nUPid) {
          this.utility.emit({ event: 'FILE-INSERT-COMPLETE', data: { ...res, identifier, nMasterid: job.data.nMasterid, msg: 1 } });
          await this.deleteChunks(chunksPath, identifier);
          return;
        }
      } catch (error) {

      }


      if (isComplete) {
        if (job.data.bIsconvert && job.data.converttype != 'N') {
          if (['doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'jpg', 'jpeg', 'png', 'bmp', 'gif', 'tiff', 'zip'].includes(filetype.toLowerCase())) {

            let data = { "nMasterid": job.data.nMasterid, "nBundledetailid": res.nBundledetailid, "nUDid": nUDid, cStatus: 'P' };
            try {
              await this.fileInfo.convertLog(data)
            } catch (error) {
            }

            await this.convertQueue.add({ cPath: dirFile, data: job.data, nBundledetailid: job.data.converttype == 'C' ? res.nBundledetailid : null }, { removeOnComplete: true, removeOnFail: false, timeout: 1000 * 60 * 60 * 1, attempts: 3, backoff: 1000 * 60 * 5 });
          }
        }
        if (['msg'].includes(filetype.toLowerCase())) {
          let data = { "nMasterid": job.data.nMasterid, "nBundledetailid": res.nBundledetailid, "nUDid": nUDid, cStatus: 'P' };
          try {
            if (job.data.bIsconvert && job.data.converttype != 'N') {
              await this.fileInfo.convertLog(data)
            }
          } catch (error) {
          }

          await this.convertEmailQueue.add({ cPath: dirFile, data: job.data, nBundledetailid: res.nBundledetailid }, { removeOnComplete: true, removeOnFail: false, timeout: 1000 * 60 * 60 * 1, attempts: 3, backoff: 1000 * 60 * 5 });
        }
        // console.log('Continue to copy file');
        if (storesOriginal) {
          this.logService.info(`Adding to queue at  `, `upload/${nUPid}/${job.data.identifier}`);
          // await this.elasticFileExtraction.add({ data: { cPath: dirFile, nBundledetailid: res.nBundledetailid, nBundleid: job.data.nBundleid, nSectionid: job.data.nSectionid, nCaseid, fileAvailable: true } }, { removeOnComplete: true, removeOnFail: true, timeout: 1000 * 60 * 60 * 1, attempts: 3, backoff: 1000 * 60 * 5 });
          const ocr = ocrPdf
            ? { ocr: uploadOcrJob({ nCaseid, nBundledetailid: res.nBundledetailid, nMasterid: job.data.nMasterid, identifier: job.data.identifier, nUDid, nUPid, cOcrquality: job.data.cOcrquality }) }
            : {};
          const stored = storedBeforeSwitch ? { stored: true } : {};
          await this.fileCopyQueue.add({ cPath: dirFile, converttype: job.data.converttype, nBundledetailid: res.nBundledetailid ,nUPid, ...ocr, ...stored }, fileCopyJobOptions()); // BT-4: kept when it fails for good //
          await this.snapQueue.add({ cPath: dirFile, nCaseid: nCaseid, nBundledetailid: res.nBundledetailid }, { removeOnComplete: true, removeOnFail: true, timeout: 1000 * 60 * 60 * 1, attempts: 3, backoff: 1000 * 60 * 5 }); //
        }
        // if (job.data.bIsconvert && job.data.converttype != 'N') {
        //   return true;
        // }
      }

      try {
        this.logService.info(`FILE-INSERT-COMPLETE : nUDid=${nUDid}`, `upload/${nUPid}/${job.data.identifier}`)
      } catch (error) {
      }

      this.utility.emit({ event: 'FILE-INSERT-COMPLETE', data: { ...res, identifier, nMasterid: job.data.nMasterid, msg: 1 } });
      if (job.data.bisTranscript) {
        this.utility.emit({ event: 'FILE-INSERT-COMPLETE', data: { ...res, identifier, nMasterid: job.data.nMasterid, msg: 1 } }, 'REALTIME-FILE-UPLOAD');
      }
    } else {
      isComplete = false;

      try {
        this.logService.error(`FILE-INSERT-Failed : nUDid=${nUDid} ERROR : ${JSON.stringify(res)}`, `upload/${nUPid}/${job.data.identifier}`);
      } catch (error) {
      }

      this.utility.emit({ event: 'FILE-INSERT-FAILED', data: { identifier, nMasterid: job.data.nMasterid, msg: -1 } });
      track(() => this.runs?.fileFailed(nUPid, identifier, 'The document could not be saved.', { name: shownName }));
      this.recordFailed(job.data, 'save', res?.value ?? res?.error ?? 'The document could not be saved.', null);
      if (job.data.bisTranscript) {
        this.utility.emit({ event: 'FILE-INSERT-COMPLETE', data: { ...res, identifier, nMasterid: job.data.nMasterid, msg: 1 } }, 'REALTIME-FILE-UPLOAD');
      }
    }


    /*  // console.log('Process completed.');
    });

    writeStream.end();*/
    await this.deleteChunks(chunksPath, identifier);
  }


  /*private async clearBullData(job: Job) {
    const keys = [
      // Add the Redis keys used by Bull here
      `bull:${this.fileMergeQueue.name}:completed`,
      `bull:${this.fileMergeQueue.name}:delayed`,
      `bull:${this.fileMergeQueue.name}:wait`,
      `bull:${this.fileMergeQueue.name}:active`,
      `bull:${this.fileMergeQueue.name}:failed`,
      // ...
    ];

    for (const key of keys) {
      await this.rds.deleteList(key);
    }
  }*/

  // ---- Upload records (UPLOAD_RECORDS_ENABLED). Each starts in the background and never fails or holds up the upload.

  /** A batch's upload file: the case and batch every record needs; null without a batch (nothing is recorded). */
  private recordRef(data: any): { nCaseid: string; nUPid: string } | null {
    return this.records?.enabled && data?.nUPid && data?.nCaseid ? { nCaseid: data.nCaseid, nUPid: data.nUPid } : null;
  }

  /** The document is saved: audited (saved or replaced), its stored file recorded, and the batch's load file applied. */
  private recordSaved(data: any, dirFile: string, res: any, storesOriginal: boolean): void {
    const ref = this.recordRef(data);
    if (!ref) return;
    const records = this.records!;
    const nUDid = data.nUDid ?? null;
    const nBundledetailid = res?.nBundledetailid ?? null;
    const replaced = isReplaceTarget(data.nBundledetailid);
    const common = { cName: data.cFilename, cStatus: res?.cStatus };
    const jDetails = replaced
      ? { step: 'saved', cOldPath: res?.cOldpath || null, cNewPath: dirFile, ...common }
      : { step: 'saved', cPath: dirFile, ...common };
    const who = { nMasterid: data.nMasterid ?? null, cSource: 'upload-app' as const };
    records.later('record saved', () => records.audit(ref, [{ cAction: replaced ? 'replaced' : 'uploaded', nUDid, nBundledetailid, jDetails }], who));
    const joined = data.joined;
    if (storesOriginal && joined && Number.isSafeInteger(joined.bytes) && typeof joined.sha256 === 'string') {
      records.later('record stored file', () => records.stored(ref,
        [{ nUDid, nBundledetailid, cRole: 'document', cPath: dirFile, nBytes: joined.bytes, cSha256: joined.sha256 }]));
    }
    if (nBundledetailid) {
      records.later('after saved', () => records.afterSaved({ ...ref, nUDid, nBundledetailid, nMasterid: data.nMasterid ?? null, cPath: dirFile }));
    }
  }

  /** The ZIP is accepted for unpacking: its stored file (role 'zip') and an audit row. */
  private recordZipAccepted(data: any, dirFile: string, nJobid: string): void {
    const ref = this.recordRef(data);
    if (!ref) return;
    const records = this.records!;
    const nUDid = data.nUDid ?? null;
    records.later('record zip', () => records.audit(ref,
      [{ cAction: 'uploaded', nUDid, jDetails: { step: 'unpack_queued', nJobid, cName: data.cFilename } }],
      { nMasterid: data.nMasterid ?? null, cSource: 'upload-app' }));
    const joined = data.joined;
    if (joined && Number.isSafeInteger(joined.bytes) && typeof joined.sha256 === 'string') {
      records.later('record zip stored', () => records.stored(ref,
        [{ nUDid, cRole: 'zip', cPath: dirFile, nBytes: joined.bytes, cSha256: joined.sha256 }]));
    }
  }

  private recordFailed(data: any, step: string, reason: unknown, nBundledetailid: string | null): void {
    const ref = this.recordRef(data);
    if (!ref) return;
    const records = this.records!;
    const cReason = String(reason ?? '').slice(0, 1000);
    records.later('record failed', () => records.audit(ref,
      [{ cAction: 'failed', nUDid: data.nUDid ?? null, nBundledetailid: nBundledetailid ?? null, jDetails: { step, cReason, cName: data.cFilename } }],
      { nMasterid: data.nMasterid ?? null, cSource: 'upload-app' }));
  }

  /** Safe Replace: true only when the replacement is in storage with the size it has on disk. */
  private async storeReplacement(dirFile: string): Promise<boolean> {
    try {
      return (await this.filecopy.storeReplacement(dirFile)) === true;
    } catch {
      return false;
    }
  }

  async deleteChunks(chunksPath: string, identifier: String): Promise<any> {
    // A recursive rm: only ever the identifier's own folder inside the chunk root.
    const chunkDir = chunkDirFor(identifier);
    if (!chunkDir || resolve(chunksPath) !== chunkDir) {
      this.logService.error(`Refused to delete chunk folder outside the chunk root`, `upload`);
      return;
    }
    try {
      // console.log('\n\r\n\rRemove redis shorted lits', this.upld.redisKey + identifier);
      this.rds.deleteList(this.upld.redisKey + identifier);

      try {

        // this.rds.deleteValue(`file:${identifier}`);
        this.rds.deleteChunks(identifier)
      } catch (error) {

      }

      await fsPromises.rm(chunksPath, { recursive: true });
      // console.log('File Deleted')
    } catch (error) {
      console.error('Failed to delete chunk directory:', error);
    }
  }

}
