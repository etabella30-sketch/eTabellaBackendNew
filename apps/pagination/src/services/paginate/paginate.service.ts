import { Injectable } from '@nestjs/common';
import { UtilityService } from '../../utility/utility.service';
import { ConfigService } from '@nestjs/config';
import { LogService } from '@app/global/utility/log/log.service';
import { DbService } from '@app/global/db/pg/db.service';
import { promises as fs, createReadStream, createWriteStream, existsSync, mkdirSync, rm } from 'fs';
const { spawn } = require("child_process");
const async = require('async');
const path = require('path');
import { S3Client, GetObjectCommand, HeadObjectCommand, DeleteObjectCommand, ListObjectVersionsCommand, PutObjectCommand } from "@aws-sdk/client-s3";
import { Readable } from 'stream';
import { Agent } from 'https';
import { NodeHttpHandler } from '@aws-sdk/node-http-handler';
import { InjectQueue } from '@nestjs/bull';
import { Queue } from 'bull';
import { PaginationRuns } from './pagination-runs';
import { attachExhibits } from './pagination-exhibits';
// P-7: storage goes through the S3 SDK only. The s3cmd upload and the `aws s3api list-object-versions` look-ups used
// to be shell strings with the unquoted object key (a space broke them, shell characters in a key ran as commands).

/**
 * P-3: why a file failed, stored by et_pagination_update_progress in Paginationtask.jFailBDid. Plain codes only: the
 * SP builds that JSON by string concatenation, so a free-text message with a quote would break its jsonb cast.
 */
export const PAGINATION_FAIL = {
  noTab: 'no-tab',
  download: 'download-failed',
  noData: 'download-empty',
  stamp: 'stamp-failed',
  upload: 'upload-failed',
  /** The stamper's exit code 3: a reference does not fit even wrapped and at the minimum size (owner 12-15: review). */
  noFit: 'no-fit',
  /** The exhibit numbers the settings show could not be read from the database. */
  exhibit: 'exhibit-failed',
} as const;

/** Exit code of the stamp script when a reference does not fit (paginate.py). */
export const STAMP_EXIT_NO_FIT = 3;


@Injectable()
export class PaginateService {


  private readonly logApp: string = 'pagination';
  paginationProcess = [];
  ptaskProcess = [];
  editfilepath = this.configService.get('PY_PAGINATION')
  catchFile = this.configService.get('PY_FILE_CATCH')
  pythonV = this.configService.get('pythonV')


  private DO_SPACES_BUCKET_NAME = this.configService.get('DO_SPACES_BUCKET_NAME');
  private ASSETS_PATH = this.configService.get('S3_SYNC_PATH');
  private S3_BUCKET_PATH = this.configService.get('S3_BUCKET_PATH');
  private S3_EXC_PATH = this.configService.get('S3_EXC_PATH');
  private s3_SPACES_ENDPOINT = this.configService.get('DO_SPACES_ENDPOINT');

  private readonly s3Client: S3Client;
  /** Admin > Processes: one run per pagination task. Never stops pagination (see PaginationRuns). */
  readonly runs: PaginationRuns;
  constructor(private db: DbService, readonly utility: UtilityService,
    readonly configService: ConfigService, private readonly logService: LogService,
    @InjectQueue('pagination-queue') private readonly deletefileQueue: Queue) {
    this.runs = new PaginationRuns(this.db, { log: (m) => this.logService.error(m, this.logApp) });

    const agent = new Agent({ keepAlive: true, maxSockets: 50, keepAliveMsecs: 60000 });
    this.s3Client = new S3Client({
      region: 'sgp1', // Set your DigitalOcean region
      endpoint: this.configService.get('DO_SPACES_ENDPOINT'),   // e.g., 'https://nyc3.digitaloceanspaces.com'
      credentials: {
        accessKeyId: this.configService.get('DO_SPACES_KEY'),
        secretAccessKey: this.configService.get('DO_SPACES_SECRET'),
      },
      maxAttempts: 5, // Retry up to 3 times
      retryMode: 'standard', // Use the standard retry mode
      forcePathStyle: this.configService.get('DO_S3') == 'MINIO', // Required for MinIO
      requestHandler: new NodeHttpHandler({
        httpsAgent: agent,
        connectionTimeout: 60000, // 30 seconds for connection
        socketTimeout: 60000,     // 30 seconds for socket
      }),
    });
  }




  async processPaginationData(res, body): Promise<any> {
    return new Promise(async (resolve, reject) => {

      try {
        await fs.mkdir(this.configService.get('ASSETS') + 'temp', { recursive: true });
        console.log(`Directory created or already exists `);
      } catch (error) {
        console.error(`Failed to create directory: ${error.message}`);
      }

      // console.log('processPaginationData', res, body)
      const { jsonData, nCaseid, nPtaskid, jUsers, nLogid } = res;
      // console.log(jsonData, nCaseid, nPtaskid, jUsers, nLogid)
      this.logService.info(`Pagination start with data length ${jsonData?.length} by user ${body.nMasterid}`, this.logApp)
      // "Exhibit number only" / "both": each file's exhibit number rides on its job (one query for the task).
      await attachExhibits(this.db, jsonData, (m) => this.logService.error(m, this.logApp));
      try {
        if (!this.paginationProcess.find(e => e.nCaseid === nCaseid && e["isProcess"] === true)) {
          this.logService.info(`Already Pagination data not  found for selected case by user ${body.nMasterid}`, this.logApp)
          this.paginationProcess.push({ "nPtaskid": nPtaskid, "isProcess": true, nCaseid: nCaseid, jsonData: jsonData, jUsers: jUsers, nLogid: nLogid });
          await this.runs.begin({ nPtaskid, nCaseid, nSectionid: body?.nSectionid, nBundleid: body?.nBundleid, nMasterid: body?.nMasterid, total: jsonData?.length ?? 0 });
          // console.log('getPagination', this.paginationProcess)
          this.logService.info(`Pagination data added in queue by user ${body.nMasterid}`, this.logApp)

          this.processJsonData(this.paginationProcess.find(e => e.nPtaskid === nPtaskid)["jsonData"], nPtaskid, body.nMasterid, nLogid, nCaseid)
            .then(() => {
              try {
                // var ind = this.paginationProcess.findIndex(e => e.nPtaskid === nPtaskid);
                // // this.update_final(nPtaskid, body.nMasterid, 'C');
                // this.paginationProcess.splice(ind, 1);
              } catch (error) {

              }
              resolve(true)
            })
            .catch((error) => {
              try {
                var ind = this.paginationProcess.findIndex(e => e.nPtaskid === nPtaskid);
                // this.update_final(nPtaskid, body.nMasterid, 'F');
                this.paginationProcess.splice(ind, 1);
                this.logService.error(`Pagination Failed with error ${error} by user ${body.nMasterid}`, this.logApp)
                void this.runs.failed(nPtaskid, 'Pagination stopped with an error.');
              } catch (error) {

              }
              resolve(false);
              // console.log("Error:", error);
            });
        } else {
          this.logService.info(`Already Pagination data length found for selected case by user ${body.nMasterid}`, this.logApp)
          await this.runs.begin({ nPtaskid, nCaseid, nSectionid: body?.nSectionid, nBundleid: body?.nBundleid, nMasterid: body?.nMasterid, total: jsonData?.length ?? 0 });
          this.logService.info(`Pagination data added in queue by user ${body.nMasterid}`, this.logApp)
          this.paginationProcess.filter(e => e["isProcess"] === true && e.nCaseid === nCaseid).map(e => {
            jsonData.map(x => { x["nNPtaskid"] = nPtaskid, x["nLogid"] = nLogid })
            Array.prototype.splice.apply(e.jsonData, [e.jsonData.length, 0].concat(jsonData));
            this.add_inqueue(nPtaskid, e.nPtaskid);
          });
          resolve(true);
          // console.log(this.paginationProcess.find(e => e.nCaseid === nCaseid && e["isProcess"] === true));
        }
      } catch (e) {
        resolve(false);
        this.logService.error(`Pagination Failed with error ${e} by user ${body.nMasterid}`, this.logApp)
        console.log("error", e);
      }
    })

  }





  add_inqueue(nPtaskid, nQPtaskid) {
    let res = this.db.executeRef('pagination_add_queue', { nPtaskid: nPtaskid, nQPtaskid: nQPtaskid })
  }

  async processJsonData(jsonData, nPtaskid, nMasterid, nLogid, nCaseid): Promise<any> {
    try {
      let logApp = `${this.logApp}/${nMasterid}/${nPtaskid}`
      this.ptaskProcess.push({ t: nPtaskid, c: nCaseid, S: false });
      this.downloadfile(nPtaskid, nMasterid, nLogid, jsonData, logApp)
      // for (const [index, element] of jsonData.entries()) {
      //   await new Promise<void>((resolve, reject) => {
      //     this.logService.info(`Pagination start from queue ${index}/${jsonData.length} file path ${JSON.stringify(element)} for ${nMasterid}`, this.logApp)
      //     this.editFile(element, (flag) => {
      //       this.logService.info(`Pagination End from queue ${index}/${jsonData.length} file path ${JSON.stringify(element)} for ${nMasterid}`, this.logApp)
      //       this.update_progress(nPtaskid, nMasterid, nLogid, element, flag ? 'C' : 'F')
      //       console.log(index, jsonData.length)
      //       resolve();
      //     });

      //   });

      //   if (this.paginationProcess.find(e => e.nPtaskid === nPtaskid) && !this.paginationProcess.find(e => e.nPtaskid === nPtaskid)["isProcess"]) {
      //     console.log('break', nPtaskid)
      //     break;
      //   }
      // }
    } catch (error) {

    }
    return true;
  }


  async purgeCdnCache(fileKey: string, nID, logApp): Promise<void> {

    spawn(this.pythonV, [this.editfilepath, fileKey]);
  }

  async downloadfile(nPtaskid, nMasterid, nLogid, jsonData, logApp) {
    let isCancelled = false;

    this.logService.log(`DOWNLOAD FILE METHOD  : ${nPtaskid}`, logApp);
    const assetsFolder = path.join(__dirname, 'assets');
    const sessionFolder = path.join(assetsFolder, `session_${nPtaskid}`);

    const copyfileProcess = async.queue(async (job, done) => {
      const { nID, cPath } = job.element;
      const { tempFilePath, originalFileName, sessionFolder, nPtaskid } = job;
      if (isCancelled) {
        console.log('Skipping stream processing due to cancellation');

        let int = this.paginationProcess.findIndex(e => e.nPtaskid == nPtaskid)
        if (int != -1) {
          this.paginationProcess.splice(int, 1);
        }
        rm(sessionFolder, { recursive: true }, (err) => {
          if (err) {
            console.error(`Error removing session folder: ${sessionFolder}`);
          }
        });
        return;
      }
      this.logService.log(`Upload Start: ${nID}`, logApp);
      // P-3: a failed upload is recorded as 'F' (not 'C'), and the S3 versions are left alone.
      await this.uploadAndRecord(job, nPtaskid, nMasterid, nLogid, logApp);
      await this.deletefileQueue.add('FILEDELETE', { tempFilePath: `${sessionFolder}/${originalFileName}`, nID, logApp });
      const obj = jsonData.find(a => a.nID === nID);
      if (obj) {
        obj['isUpload'] = true;
      }
      // console.log('REMAIN', jsonData && jsonData.length ? jsonData.filter(a => !a.isUpload).length : 0);

      this.logService.log(`Upload END: ${nID} REMAIN ${jsonData && jsonData.length ? jsonData.filter(a => !a.isUpload).length : 0}`, logApp);
      if (!jsonData || !jsonData.filter(a => !a.isUpload).length) {
        console.log('ALL FILE Uploaded')
        this.logService.log(`ALL FILE Uploaded`, logApp);
        rm(sessionFolder, { recursive: true }, (err) => {
          if (err) {
            console.error(`Error removing session folder: ${sessionFolder}`);
          }
        });
      }

    }, 3)

    copyfileProcess.drain((job) => {
      // this.update_final(nPtaskid, nMasterid, 'C')

    })


    const paginationTask = async.queue(async (job, done) => {
      const { nID } = job.element;
      try {
        if (isCancelled) {
          console.log('Skipping stream processing due to cancellation');
          let int = this.paginationProcess.findIndex(e => e.nPtaskid === nPtaskid)
          if (int !== -1) {
            this.paginationProcess.splice(int, 1);
          }
          return;
        }


        this.logService.log(`PAGINATION START: ${nID} REMAIN ASYNC QUEUE: ${paginationTask?.length()}`, logApp);
        try {
          console.log('PAGINATION FILE');

          const { tempFilePath, originalFileName, sessionFolder, nPtaskid } = job;
          const element = jsonData.find(a => a.nID === nID);
          const index = jsonData.findIndex(a => a.nID === nID);

          if (this.paginationProcess.find(e => e.nPtaskid === nPtaskid && e["isProcess"] === false)) {
            isCancelled = true
          }

          let flag: boolean = await this.editFile(element, tempFilePath, `${sessionFolder}/${originalFileName}`, logApp)
          const obj = jsonData.find(a => a.nID === nID);
          if (obj) {
            obj['isPaginate'] = true;
          }
          this.logService.log(`PAGINATION END: ${nID} with STATUS ${flag} REMAIN ASYNC QUEUE: ${jsonData && jsonData.length ? jsonData.filter(a => !a.isPaginate).length : 0}`, logApp);

          if (flag) {
            this.deletefileQueue.add('FILEDELETE', { tempFilePath, nID, logApp });
            copyfileProcess.push(job)
          } else {
            if (obj) {
              obj['isUpload'] = true;
            }
            this.update_progress(nPtaskid, nMasterid, nLogid, element, 'F', undefined, element?.['cFailReason'] || PAGINATION_FAIL.stamp)
            this.deletefileQueue.add('FILEDELETE', { tempFilePath, nID, logApp });
            // await this.deletefileQueue.add('FILEDELETE', { tempFilePath: `${sessionFolder}/${originalFileName}`, nID, logApp });
          }
          // if (index == jsonData.length - 1) {
          //   this.update_final(nPtaskid, nMasterid, 'C')
          // }


        } catch (error) {
          // this.update_final(nPtaskid, nMasterid, 'F')
        }
      } catch (error) {

        this.logService.error(`STREAM ERROR: ${nID} ${error?.message}`, logApp);
      }

    }, 3)

    paginationTask.drain(() => {

    })



    const downloadQueue = async.queue(async (job, done) => {
      const { s3Params, tempFilePath, originalFileName, nPtaskid } = job;
      const { nID } = job.element;
      const element = jsonData.find(a => a.nID === nID);
      try {

        if (isCancelled) {
          console.log('Skipping stream processing due to cancellation');
          let int = this.paginationProcess.findIndex(e => e.nPtaskid === nPtaskid)
          if (int !== -1) {
            this.paginationProcess.splice(int, 1);
          }
          return;
        }

        console.log(`DOWNLOAD START:`);
        if (this.paginationProcess.find(e => e.nPtaskid === nPtaskid && e["isProcess"] === false)) {
          isCancelled = true
        }


        // const data = await this.db.executeRef('download_getdata', query);


        try {
          this.logService.log(`DOWNLOAD START ${nID}  ${tempFilePath}`, logApp)
          console.log(`\n Params `, s3Params);
          const getCommand = new GetObjectCommand(s3Params);
          const { Body } = await this.s3Client.send(getCommand);

          if (Body instanceof Readable) {
            console.log(`\n\rReadStream found for `);
            const writeStream = createWriteStream(tempFilePath);
            Body.pipe(writeStream);

            await new Promise((resolve, reject) => {
              writeStream.on('finish', resolve);
              writeStream.on('error', (err) => {
                console.error('ERROR ', err)
                reject(err)
              });
            });

            console.log(`File downloaded: ${tempFilePath}`);
            this.logService.log(`DOWNLOAD COMPLETE ${nID} ${tempFilePath}`, logApp)
            // Enqueue STREAM task
            // await job.queue.add('STREAM', { tempFilePath, originalFileName, folderPath });

            this.logService.log(`ON COMPLETE PUSH TO PAGINATION: ${nID} `, logApp);
            // streamQueue.push(job);
            paginationTask.push(job)
          } else {
            // P-3: no readable body used to leave the file (and the task) waiting forever.
            this.update_progress(nPtaskid, nMasterid, nLogid, element, 'F', undefined, PAGINATION_FAIL.noData)
            this.logService.error(`Download returned no data ${nID} ${originalFileName}`, logApp)
          }
        } catch (error) {
          this.update_progress(nPtaskid, nMasterid, nLogid, element, 'F', undefined, PAGINATION_FAIL.download)
          this.logService.error(`Error downloading file  ${nID}  ${originalFileName}: ${error.message}`, logApp)
          console.error(`Error downloading file ${originalFileName}: ${error.message}`);
          //   throw error;
        }
      } catch (error) {
        this.update_progress(nPtaskid, nMasterid, nLogid, element, 'F', undefined, PAGINATION_FAIL.download)
        this.logService.error(`Error downloading file  ${job?.nID}  ${job?.originalFileName}: ${error.message}`, logApp)
        console.log(error)
      }

    }, 2)


    if (!existsSync(sessionFolder)) {
      mkdirSync(sessionFolder, { recursive: true });
    }

    // console.log('File data', JSON.stringify(jsonData))

    for (const [index, element] of jsonData.entries()) {
      this.logService.info(`Pagination start from queue ${index}/${jsonData.length} file path ${JSON.stringify(element)} for ${nMasterid}`, logApp)

      const fileName = element.cPath.substring(element.cPath.lastIndexOf('/') + 1);
      const originalFileName = fileName.replace(/[^a-zA-Z0-9.\-_]/g, '_');
      const tempFilePath = path.join(sessionFolder, element.nID + '-' + fileName);
      try {
        if (element.cFVer && element.cFVer != 'null') {
          element.cFVer = await this.getFirstVersion(element.cPath)
          try {
            this.db.executeRef('upload_update_fver', { cFVer: element.cFVer, nBundledetailid: element.nID });
          } catch (error) { }
        }
      } catch (error) {

      }

      // OCR D11 (a): a searchable OCR copy is stamped instead of the original, and is never deleted afterwards.
      await this.applyOcrVersion(element);
      console.log('element', element)
      const s3Params = this.downloadParams(element);
      console.log('s3Params param for download', JSON.stringify(s3Params));
      // console.log(`DOWNLOAD START:${nPtaskid} `, nMasterid, nLogid, s3Params, originalFileName, tempFilePath);
      const failure = this.failBeforeDownload(element);
      if (failure) {
        element['isUpload'] = true;
        this.update_progress(nPtaskid, nMasterid, nLogid, element, 'F', undefined, failure)
      } else {
        downloadQueue.push({ nPtaskid, nMasterid, nLogid, element, s3Params, originalFileName, tempFilePath, sessionFolder });
      }


      // if (this.paginationProcess.find(e => e.nPtaskid == nPtaskid) && !this.paginationProcess.find(e => e.nPtaskid == nPtaskid)["isProcess"]) {
      //   console.log('break', nPtaskid)
      //   break;
      // }
    }
  }

  /**
   * OCR 2026-12-16, decision D11 (a). A file OCR'd by the new worker has its searchable copy as a storage version of
   * the same key (BDAttributes.cOcrVer). Pagination stamps that copy when storage still has it (so the stamped file
   * stays searchable) and keeps it when old versions are removed. When the lookup fails it is not known whether such a
   * copy exists, so no old version of this file is deleted at all (one extra version stays; nothing is lost); the
   * same while an OCR job is writing the file (bOcrBusy).
   * Sets on the element: cBaseVer (version to stamp), keepVersions, bKeepAllVersions.
   */
  async applyOcrVersion(element: Record<string, any>): Promise<void> {
    const state = await this.ocrVersionState(element?.nID);
    if (!state.ok || state.busy) element['bKeepAllVersions'] = true;
    const ocr = state.cOcrVer;
    if (!ocr) return;
    element['keepVersions'] = [ocr];
    const all = await this.getAllVersion(element.cPath);
    if (all?.some((v) => v.VersionId === ocr)) {
      element['cBaseVer'] = ocr;
    } else {
      this.logService.error(`OCR copy ${ocr} of ${element?.nID} is not in storage; the original is stamped`, this.logApp);
    }
  }

  /** A file's OCR copy (et_ocr3_versions): ok false when the lookup failed; busy when an OCR job is writing the file. */
  async ocrVersionState(nID: unknown): Promise<{ ok: boolean; cOcrVer: string | null; busy: boolean }> {
    try {
      const res = await this.db.executeRef('ocr3_versions', { nBundledetailid: nID });
      if (!res?.success) throw new Error(res?.error || 'no answer');
      const row = res.data?.[0]?.[0];
      const ocr = row?.['cOcrVer'] && row['cOcrVer'] !== 'null' ? String(row['cOcrVer']) : null;
      return { ok: true, cOcrVer: ocr, busy: row?.['bOcrBusy'] === true };
    } catch (error) {
      this.logService.error(`OCR version lookup failed for ${nID}; no old version will be deleted: ${error?.message ?? error}`, this.logApp);
      return { ok: false, cOcrVer: null, busy: false };
    }
  }

  /** The storage version pagination downloads and stamps: the OCR copy when set, else the original ('null' = unversioned). */
  downloadParams(element: Record<string, any>): { Bucket: string; Key: string; VersionId: string } {
    return {
      Bucket: this.DO_SPACES_BUCKET_NAME,
      Key: element.cPath,
      VersionId: element['cBaseVer'] || element.cFVer || 'null',
    };
  }

  /** Why a file fails before it is even downloaded, or null: no tab reference, or its exhibit number unreadable. */
  failBeforeDownload(element: Record<string, any>): string | null {
    if (!element?.['cTab']) return PAGINATION_FAIL.noTab;
    if (element['bExhibitFailed']) return PAGINATION_FAIL.exhibit;
    return null;
  }

  /** The oldest version id of exactly `fileKey` (the clean original that pagination stamps), or null. */
  async getFirstVersion(fileKey: string) {
    const all = await this.getAllVersion(fileKey);
    if (!all || !all.length) {
      this.logService.info(`No versions found for file: ${fileKey}`, this.logApp);
      return null;
    }
    const oldest = [...all].sort((a, b) => new Date(a.LastModified).getTime() - new Date(b.LastModified).getTime())[0];
    this.logService.info(`First File Version ID: ${oldest.VersionId}`, this.logApp);
    return oldest.VersionId;
  }


  async editFile(jsonData, input, output, logApp): Promise<boolean> {
    return new Promise((resolve, reject) => {
      // print_log(`Start file ${new Date().toISOString(), jsonData.cPath}`)
      this.logService.info(`Push to python file`, logApp)
      jsonData['input'] = input;
      jsonData['output'] = output;
      delete jsonData['cFailReason'];
      console.log('Input output files - ', input, output)
      const pythonProcess = spawn(this.pythonV, [this.editfilepath, JSON.stringify(jsonData), logApp]);

      pythonProcess.stdout.on("data", (data) => {
        this.logService.info(`Responce to python file success ${data.toString().trim()}`, logApp)
        // console.log('step 3 res', data.toString().trim());
      });
      pythonProcess.stderr.on("data", (data) => {
        this.logService.info(`Responce to python file error ${data.toString().trim()}`, logApp)
        console.log(data.toString().trim())
        // print_log(`stderr: ${data.toString().trim()}`);
      });
      // P-3: a python that cannot start emits 'error'; settle as failed instead of hanging the file.
      let settled = false;
      const settle = (ok: boolean) => { if (!settled) { settled = true; resolve(ok); } };
      pythonProcess.on("error", (err) => {
        this.logService.error(`Python could not start: ${err?.message}`, logApp)
        settle(false);
      });
      pythonProcess.on("close", async (code) => {
        if (code === 0) {
          // P-3: exit 0 is not enough (older stamp scripts exited 0 after an error): the stamped PDF must exist.
          const written = await fs.stat(output).then((s) => s.isFile() && s.size > 0).catch(() => false);
          if (!written) {
            this.logService.error(`Python exited 0 but wrote no stamped file ${output}`, logApp)
            settle(false);
            return;
          }
          this.logService.info(`Responce to python file close with code ${code} success`, logApp)
          settle(true);
        } else {
          this.logService.info(`Responce to python file close with code ${code} failed`, logApp)
          if (code === STAMP_EXIT_NO_FIT) jsonData['cFailReason'] = PAGINATION_FAIL.noFit;
          // console.log('step 3 res', code.toString().trim());
          // print_log(`Python script failed with code ${code}`);
          // reject(new Error(`Python script failed with code ${code}`));
          settle(false);
        }
      });
    });
  }


  /**
   * P-7: puts the stamped PDF at exactly `cPath` (the key is an SDK parameter, never shell text). Streams the file with
   * its length, so large bundles are not read into memory. Rejects when the file is missing or storage refuses it.
   */
  async uploadStamped(localPath: string, cPath: string): Promise<void> {
    const { size } = await fs.stat(localPath);
    const body = createReadStream(localPath);
    // A read error reaches the SDK (which rejects); without a listener it would also crash the process.
    body.on('error', () => undefined);
    try {
      await this.s3Client.send(new PutObjectCommand({
        Bucket: this.DO_SPACES_BUCKET_NAME,
        Key: cPath,
        Body: body,
        ContentLength: size,
        ContentType: 'application/pdf',
      }));
    } finally {
      body.destroy();
    }
  }

  /**
   * P-3: uploads one stamped file and records the outcome. A failed upload is 'F' with reason upload-failed and the
   * S3 versions are not touched (before, the error was only logged and the file was recorded 'C' with its new page
   * reference while storage still held the old PDF). Returns whether the upload succeeded.
   */
  async uploadAndRecord(job, nPtaskid, nMasterid, nLogid, logApp): Promise<boolean> {
    const { nID, cPath } = job.element;
    try {
      await this.uploadStamped(`${job.sessionFolder}/${job.originalFileName}`, cPath);
    } catch (error) {
      this.logService.error(`Upload error: ${nID} ${error?.message}`, logApp);
      await this.update_progress(nPtaskid, nMasterid, nLogid, job.element, 'F', undefined, PAGINATION_FAIL.upload);
      return false;
    }
    this.logService.log(`Upload success: ${nID}`, logApp);
    // OCR D11 (a): checked again here, just before old versions go, so an OCR copy saved while this file was being
    // stamped (or an OCR job writing it now) is never deleted.
    const state = await this.ocrVersionState(nID);
    const keep = [...(job.element?.['keepVersions'] ?? [])];
    if (state.cOcrVer && !keep.includes(state.cOcrVer)) keep.push(state.cOcrVer);
    const keepAll = job.element?.['bKeepAllVersions'] === true || !state.ok || state.busy;
    const lastVersion = await this.removeOldVersion(cPath, keep, keepAll);
    this.logService.log(`update progress C : ${nID}`, logApp);
    await this.update_progress(nPtaskid, nMasterid, nLogid, job.element, 'C', lastVersion);
    return true;
  }


  async update_progress(nPtaskid, nMasterid, nLogid, mdl, flag, lastVersion?, cReason?: string): Promise<any> {
    console.log('UPDATING PROGRESS', flag)
    // Admin > Processes: a file added from another task (nNPtaskid) counts on that task's own run.
    await this.runs.file(mdl?.["nNPtaskid"] || nPtaskid, flag, mdl ?? {}, cReason);
    try {

      let res = await this.db.executeRef('pagination_update_progress', { nMasterid: nMasterid, nPtaskid: nPtaskid, nQPtaskid: (mdl["nNPtaskid"] ? mdl["nNPtaskid"] : null), nID: mdl.nID, cStatus: flag, isComplete: false, cRefpage: mdl["cRefpage"], cLVer: lastVersion, cReason: cReason });
      if (res.data && res.data.length) {
        let data = res.data[0]
        var obj = {
          nID: mdl.nID,
          nPtaskid: nPtaskid,
          nNPtaskid: mdl["nNPtaskid"],
          comp_progres: data[0]["comp_progres"],
          total_prog: data[0]["total_prog"],
          cType: 'P', // process
          cRefpage: mdl["cRefpage"], // process
          jPagination: mdl["jPagination"], // process
          cStatus: data[0]["cStatus"],
          nCaseid: data[0]["nCaseid"],
          // P-3 (additive): this file's own outcome, 'C' paginated or 'F' failed, and why it failed.
          cFileStatus: flag,
          cReason: cReason,
        };

        if (data[0]["comp_progres"] === data[0]["total_prog"]) {
          this.update_final(nPtaskid, nMasterid, 'C')
          let int = this.paginationProcess.findIndex(e => e.nPtaskid === nPtaskid)
          this.paginationProcess.splice(int, 1);
        }
        if (data[0]["cStatus"] === 'S') {
          console.log('Stop pagination -', nPtaskid)
          let int = this.paginationProcess.findIndex(e => e.nPtaskid === nPtaskid)
          if (int > -1)
            this.paginationProcess[int]["isProcess"] = false;
        }

        for (let user of data[0].jUsers) {
          this.utility.emit({ event: 'PAGINATION-PROGRESS', data: { identifier: '', nMasterid: user, data: obj } });
        }
      }
      const data = { nPtaskid: nPtaskid, nNPtaskid: mdl["nNPtaskid"], nLogid: mdl["nLogid"] ? mdl["nLogid"] : nLogid, cStatus: flag, "nBundledetailid": mdl.nID }
      this.insertLog(nMasterid, data, flag)
      return res.data[0]
      // for (let user of data[0].jUsers) {
      //     this.utility.emit({ event: 'PAGINATION-PROGRESS', data: { identifier: '', nMasterid: nMasterid, data: obj } });
      // }
    } catch (error) {
      console.error(error);
    }


  }

  async update_final(nPtaskid, nMasterid, flag) {
    if (flag === 'S') {
      // Stop on the Documents page: end this task's run and the runs of tasks added to it (read before the splice below).
      const merged = (this.paginationProcess.find(e => e.nPtaskid === nPtaskid)?.jsonData ?? [])
        .map(x => x?.["nNPtaskid"]).filter(Boolean);
      for (const t of new Set<string>([nPtaskid, ...merged])) await this.runs.stopped(t);
    }

    let res = await this.db.executeRef('pagination_update_progress', { nPtaskid: nPtaskid, cStatus: flag, isComplete: flag === 'S' ? false : true, isStop: flag === 'S' ? true : false });
    // let res = await this.db.executeRef('pagination_update_progress', { nPtaskid: nPtaskid, cStatus: flag, isComplete: true });

    if (res.data && res.data.length) {
      let data = res.data[0]
      //  console.log('EXPORT-PROGRESS', data[0])
      try {
        var obj = {
          rec_type: 'PAGINATION-PROGRESS',
          nPtaskid: nPtaskid,
          cType: 'F', // final
          cStatus: data[0]["cStatus"],
          nUserid: nMasterid,
          nCaseid: data[0]["nCaseid"],
        };
        for (let user of data[0].jUsers) {
          this.utility.emit({ event: 'PAGINATION-PROGRESS', data: { identifier: '', nMasterid: user, data: obj } });
        }
        this.sendNotification(data[0]["nCaseid"], nMasterid, true)
        let int = this.paginationProcess.findIndex(e => e.nPtaskid == nPtaskid)
        this.paginationProcess.splice(int, 1);
      } catch (error) {

        console.log('final PAGINATION-PROGRESS', error)

      }
    }
  }


  async insertLog(nMasterid, data, flag, jOther?) {
    let origin = this.configService.get('ORIGIN');
    data = data ? data : {};
    data['O'] = origin;
    try {
      const log_data = {
        "nLCatid": flag === 'C' ? 54 : 53,
        "nMasterid": nMasterid,
        "jData": data,
      }
      await this.db.executeRef('log_insert', log_data);
    } catch (error) {

    }
  }


  async sendNotification(nCaseid: any, nMasterid: string, status: boolean) {
    if (!nCaseid) return;
    this.logService.info(`Notification send for ${nCaseid}`, `pagination/notification`);
    try {
      const users = await this.getUploadUser(nCaseid);
      if (users?.length) {
        users.forEach(a => {
          a.cTitle = `Pagination ${status ? 'successful' : 'failed'} `;
          a.cMsg = `Pagination ${status ? 'successful' : 'failed'} | Case no. ${a.cCaseno}`;
          a.nRefuserid = nMasterid
          this.utility.emit(a, `notification`);
        })
      }
    } catch (error) {
      console.log(error);
    }
  }


  async getUploadUser(nCaseid: string): Promise<any[]> {
    try {
      let res = await this.db.executeRef('notifications_caseusers', { nCaseid: nCaseid })
      if (res.success) {
        return res.data[0];
      } else {
        return [];
      };
    } catch (error) {

    }

  }

  /**
   * Deletes the versions between the original (oldest) and the newest, except those in `keep` (OCR D11 a: the OCR
   * copy). `keepAll` deletes nothing. Answers the newest version id.
   */
  async removeOldVersion(s3Path: string, keep: string[] = [], keepAll = false): Promise<string> {
    try {
      console.log('Fetching veriosn', s3Path)
      if (!s3Path) {
        this.logService.error(`${s3Path} not found for update version`, this.logApp)
        return;
      }
      const sortedVersions = (await this.getAllVersion(s3Path)) || [];
      // Older versions, newest first, so the last one kept below is always the original upload (P-7: no longer
      // trusts the order the listing happens to come back in).
      const versions = sortedVersions.filter(e => !e.IsLatest)
        .sort((a, b) => new Date(b.LastModified).getTime() - new Date(a.LastModified).getTime())
        .map(e => e.VersionId);
      console.log(`🆔 File Version ID: ${versions}`);
      this.logService.info(`File Version ID: ${versions}`, this.logApp);
      if (!versions || !versions.length) {
        this.logService.error(`${s3Path} version not found`, this.logApp)
        return;
      }
      // let res = await this.db.executeRef('upload_update_fver', { cFVer: version, nBundledetailid });
      console.log('versions', versions)
      const kept = new Set((keep ?? []).filter((k) => !!k));
      versions.forEach((element, index) => {
        if (!keepAll && versions.length != (index + 1) && !kept.has(element)) {
          // Not awaited (as before), but a failed delete must not become an unhandled rejection.
          this.deleteSpecificVersion(element, s3Path).catch(() => undefined)
        }
      });
      return sortedVersions.filter(e => e.IsLatest).map(e => e.VersionId)[0];
    } catch (error) {

    }
  }

  async deleteSpecificVersion(versionId, s3Path) {
    try {
      const deleteCommand = new DeleteObjectCommand({
        Bucket: this.DO_SPACES_BUCKET_NAME,
        Key: s3Path,
        VersionId: versionId
      });

      const response = await this.s3Client.send(deleteCommand);
      console.log(`Version ${versionId} deleted successfully!`);
      return response;
    } catch (error) {
      console.error('Error deleting version:', error);
      throw error;
    }
  }

  async getAllVersion(fileKey: string): Promise<any[] | null> {
    try {
      // P-7: ListObjectVersions through the SDK, every page, keeping only versions of exactly this key (a prefix
      // listing of "a.pdf" also returns "a.pdf.bak"). Same order as the listing (newest first per key).
      const found: any[] = [];
      let KeyMarker: string | undefined;
      let VersionIdMarker: string | undefined;
      for (;;) {
        const page: any = await this.s3Client.send(new ListObjectVersionsCommand({
          Bucket: this.DO_SPACES_BUCKET_NAME, Prefix: fileKey, KeyMarker, VersionIdMarker,
        }));
        for (const v of page?.Versions ?? []) {
          if (v.Key === fileKey) found.push(v);
        }
        if (!page?.IsTruncated) break;
        KeyMarker = page.NextKeyMarker;
        VersionIdMarker = page.NextVersionIdMarker;
        if (!KeyMarker) break;
      }

      if (found.length > 0) {
        return found;
      } else {
        console.log("❌ No versions found.");
        this.logService.info(`No versions found for file: ${fileKey}`, this.logApp);
        return null
      }
    } catch (error) {
      console.error("❌ Error fetching file versions:", error);
      this.logService.error(`Error fetching file versions: ${JSON.stringify(error)}`, this.logApp);
    }
    return null
  }


}
