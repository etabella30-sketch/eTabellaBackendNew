import { Processor, Process, OnQueueFailed } from '@nestjs/bull';
import { Job } from 'bull';
import { createReadStream, createWriteStream, existsSync, unlinkSync, promises as fsPromises } from 'fs';
import { createHash, randomBytes } from 'crypto';
import { basename, dirname, join } from 'path';
import { UploadService } from '../upload.service';
import { UtilityService } from '../services/utility/utility.service';
import { Queue } from 'bull';
import { InjectQueue } from '@nestjs/bull';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { ConfigService } from '@nestjs/config';
import { LogService } from '@app/global/utility/log/log.service';
import { chunkDirFor, chunkFileFor, resolveUploadDocPath } from '../utility/upload-paths';
import { readPartChecksum } from '../utility/upload-parts';
import { Optional } from '@nestjs/common';
import { UploadRunsService } from '../services/upload-runs/upload-runs.service';
import { track } from '../services/upload-runs/upload-runs';
import { UploadRecordsService } from '../services/upload-records/upload-records.service';
import { isStallLimit } from '../services/zip/unzip-queue';
import { JOIN_GIVE_UP_WORDS, JOIN_STALL_WORDS } from './join-queue';

@Processor('file-specific-merge')
export class FileMergeProcessor {
  constructor(private readonly upld: UploadService, private readonly redisDbService: RedisDbService,
    private readonly utility: UtilityService,
    @InjectQueue('file-merge') private fileMergeQueue: Queue,
    private config: ConfigService,
    private readonly logService: LogService,
    // Admin > Processes: a file whose parts cannot be put together is a failed file of its batch (upload plan 2026-12-17, D4).
    @Optional() private readonly runs?: UploadRunsService,
    // Upload records (2026-12-17, UPLOAD_RECORDS_ENABLED): absent or off, nothing below changes.
    @Optional() private readonly records?: UploadRecordsService,
  ) {
    // console.log('FileMergeProcessor initialized');
  }

  // One job per file since Phase 1, item 4: three files are joined at once, so one large file does not hold up the others.
  // (Group jobs from an earlier server must be gone before this runs: their order relied on one job at a time.)
  @Process({ name: 'merge', concurrency: 3 })
  async handleSequentialChunkMerge(job: Job) {
    const { fileId, nUPid, startChunk, endChunk, body, path } = job.data;
    try {
      // console.log(`Merging chunks for file ${fileId}`);

      this.logService.info(`Merging chunks   ${startChunk} - ${endChunk} `, `upload/${nUPid}/${fileId}`);
      // const data = await this.redisDbService.getChunkObject(fileId, null, 10);// JSON.parse(await this.redisDbService.getValue(`file:${fileId}`));
      const savePath = path;//data.path;
      let joined: { bytes: number; sha256: string } | null = null;
      // Upload records on: a file cancelled or expired before its join is not joined; it is passed on to the final
      // step, which closes it (so the batch's count still ends).
      const ended = this.records?.enabled ? await this.records.endedStatus(body?.nUDid) : null;
      if (ended) {
        this.logService.info(`Not joined: the upload file ${body?.nUDid} was ${ended === 'X' ? 'cancelled' : 'expired'}`, `upload/${nUPid}/${fileId}`);
      } else if (job.data.strict) {
        // Phase 1, item 4: the whole file once, from every part, in order, checked (complete-upload checked the parts).
        // BT-7: the temporary file is named after this job, so its next try after a restart removes what this one left.
        joined = await this.joinWhole(fileId, savePath, job.data.total, job.data.expectedBytes, String(job.id ?? ''));
        // G1: the SHA-256 of the stored file, for audit (kept in the upload's log; a document column needs a migration).
        this.logService.info(`Joined file: ${joined.bytes} bytes, sha256 ${joined.sha256}`, `upload/${nUPid}/${fileId}`);
      } else {
        // A group job queued by an earlier server.
        await this.mergeChunks(startChunk, endChunk, fileId, savePath);
      }
      // console.log(`Completed merging for chunks ${startChunk} to ${endChunk} of file ${fileId}`);
      this.logService.info(`Chunk merge complete   ${startChunk} - ${endChunk} `, `upload/${nUPid}/${fileId}`);

      if (body) {
        // console.log('PUSHING TO FINAL PROCESS')
        this.logService.info(`Push To Final Merge  ${JSON.stringify(body)} `, `upload/${nUPid}/${fileId}`);
        // body.path = path;
        // `task${nUPid}`, 
        // Upload records on: the size and SHA-256 of the join ride with the body (the stored-file record).
        const next = this.records?.enabled && joined ? { ...body, joined } : body;
        await this.fileMergeQueue.add(next, { removeOnComplete: true, removeOnFail: true, timeout: 1000 * 60 * 60 * 1, attempts: 3, backoff: 1000 * 60 * 5 }); //

       /* const total = await this.redisDbService.countInc(`task:${nUPid}:count`);
        this.logService.info(`INC ${nUPid} COUNT ${total}`, `upload/notification`);*/

      }
    } catch (error) {

      this.logService.error(`Merge failed  ${error.message} `, `upload/${nUPid}/${fileId}`);
      this.utility.emit({ event: 'MERGING-FAILED', data: { identifier: fileId, nMasterid: job.data.nMasterid } });
      track(() => this.runs?.fileFailed(nUPid, fileId, 'The parts of the file could not be put together.', {}));
    }
  }

  /**
   * Phase 1, item 4: writes parts 0 to `total` - 1 of `identifier`, in order, into the document `docPath`. A missing part
   * or a result that is not `expectedBytes` long fails the join and leaves no document. The file is written beside the
   * document under a hidden temporary name and renamed into place only when whole, so a join that runs again starts
   * afresh and never appends twice. The parts are kept: MergeProcessor removes the folder after the final step.
   * G1: a part whose checksum was kept on arrival (`<n>.sha256`) is hashed while it is copied and must still match it,
   * or the join fails the same way. Answers the size and the SHA-256 of the whole file, computed during the same copy.
   * BT-7: with the join job's id (`jobKey`) the temporary file is `.NAME.joining-job<id>`, and a file of that name left by
   * an earlier try of the same job (cut off by a restart) is removed first. Without one, or with an id that is not a plain
   * name, the temporary name is random, as before. Other files beside the document are never touched.
   */
  async joinWhole(identifier: string, docPath: string, total: number, expectedBytes: number, jobKey?: string): Promise<{ bytes: number; sha256: string }> {
    const chunksPath = chunkDirFor(identifier);
    const target = resolveUploadDocPath(this.config.get('ASSETS'), docPath);
    if (!chunksPath || !target) throw new Error('Unsafe upload identifier or path.');
    if (!Number.isInteger(total) || total < 1) throw new Error(`Not a valid number of parts: ${total}`);
    const jobTemp = joiningTempFor(target, jobKey);
    const temp = jobTemp ?? join(dirname(target), `.${basename(target)}.joining-${randomBytes(6).toString('hex')}`);
    if (jobTemp && await removeIfPresent(jobTemp)) {
      this.logService.info(`Removed ${basename(jobTemp)}, left by an earlier try of this join (cut off by a restart)`, `upload/joining`);
    }
    const buffer = Buffer.allocUnsafe(4 * 1024 * 1024);
    const whole = createHash('sha256');
    let out: fsPromises.FileHandle | null = null;
    let done = false;
    try {
      out = await fsPromises.open(temp, 'wx');
      let written = 0;
      for (let n = 0; n < total; n++) {
        const partPath = chunkFileFor(identifier, n);
        const arrivedWith = await readPartChecksum(chunksPath, n);
        const partHash = arrivedWith ? createHash('sha256') : null;
        let part: fsPromises.FileHandle;
        try {
          part = await fsPromises.open(partPath, 'r');
        } catch (error) {
          if (error?.code === 'ENOENT') throw new Error(`Part ${n} is missing (the file has parts 0 to ${total - 1})`);
          throw error;
        }
        try {
          for (;;) {
            const { bytesRead } = await part.read(buffer, 0, buffer.length, null);
            if (bytesRead === 0) break;
            const bytes = buffer.subarray(0, bytesRead);
            whole.update(bytes);
            partHash?.update(bytes);
            let offset = 0;
            while (offset < bytesRead) {
              const { bytesWritten } = await out.write(buffer, offset, bytesRead - offset);
              offset += bytesWritten;
            }
            written += bytesRead;
          }
        } finally {
          await part.close();
        }
        if (partHash && partHash.digest('hex') !== arrivedWith) {
          throw new Error(`Part ${n} does not match the checksum it arrived with`);
        }
      }
      await out.sync();
      await out.close();
      out = null;
      const size = (await fsPromises.stat(temp)).size;
      if (size !== written || (Number.isSafeInteger(expectedBytes) && size !== expectedBytes)) {
        throw new Error(`The joined file is ${size} bytes, expected ${Number.isSafeInteger(expectedBytes) ? expectedBytes : written}`);
      }
      await fsPromises.rename(temp, target);
      done = true;
      return { bytes: size, sha256: whole.digest('hex') };
    } finally {
      if (out) await out.close().catch(() => undefined);
      if (!done) await fsPromises.unlink(temp).catch(() => undefined);
    }
  }


  /**
   * BT-7: a join job Bull gives up on (it throws nothing itself: only a job cut off by restarts too often ends here)
   * removes its temporary file. Join given up (2026-12-18): it also tells the page (MERGING-FAILED: the row is marked
   * failed instead of staying "Assembling") and Admin > Processes why. Never throws.
   */
  @OnQueueFailed()
  async onJoinFailed(job: Job, error: Error): Promise<void> {
    try {
      const { path, fileId, nUPid } = job?.data ?? {};
      const target = path ? resolveUploadDocPath(this.config.get('ASSETS'), path) : null;
      const temp = target ? joiningTempFor(target, String(job?.id ?? '')) : null;
      const removed = temp ? await removeIfPresent(temp) : false;
      this.logService.error(`Join job ${job?.id ?? '?'} given up: ${error?.message ?? error}`
        + (removed ? `; removed its temporary file ${basename(temp)}` : ''), `upload/${nUPid ?? '?'}/${fileId ?? '?'}`);
    } catch { /* never throws */ }
    try {
      const { fileId, nUPid, nMasterid } = job?.data ?? {};
      if (!fileId) return;
      // the handler catches its own errors and says so itself; a job that fails here was not reported yet
      track(() => this.runs?.fileFailed(nUPid, fileId, isStallLimit(error) ? JOIN_STALL_WORDS : JOIN_GIVE_UP_WORDS, {}));
      this.utility.emit({ event: 'MERGING-FAILED', data: { identifier: fileId, nMasterid } });
    } catch { /* never throws */ }
  }

  async mergeChunks(start: number, end: number, fileId: string, savePath: string) {
    return new Promise<void>(async (valid, reject) => {
      try {
        // Chunks are read (then unlinked) only inside the chunk root, and appended only to a
        // `doc/case<id>/<name>.<type>` file under <ASSETS>/doc; anything else fails the merge.
        const chunksPath = chunkDirFor(fileId);
        const mergeFilePath = resolveUploadDocPath(this.config.get('ASSETS'), savePath);
        if (!chunksPath || !mergeFilePath) {
          reject(new Error('Unsafe upload identifier or path.'));
          return;
        }

        const writeStream = createWriteStream(mergeFilePath, { flags: 'a' });

        const processChunk = async (chunkIndex: number) => {
          if (chunkIndex > end) {
            // console.log(`Finished processing all chunks up to ${end} for file ${fileId}`);
            writeStream.end();
            return;
          }

          if (isNaN(chunkIndex)) {
            console.error(`Invalid chunk index: ${chunkIndex} for file ${fileId}`);
            reject(new Error('Chunk index is NaN.'));
            return;
          }

          const chunkFilePath = chunkFileFor(fileId, chunkIndex);
          if (chunkFilePath && existsSync(chunkFilePath)) {
            // console.log(`Merging chunk ${chunkIndex} for file ${fileId}`);
            return new Promise<void>((resolveChunk, rejectChunk) => {
              const readStream = createReadStream(chunkFilePath);

              readStream.pipe(writeStream, { end: false });

              readStream.on('end', () => {
                // console.log(`Chunk ${chunkIndex} merged successfully for file ${fileId}`);
                unlinkSync(chunkFilePath); // Optionally delete the chunk after merging
                resolveChunk();
              });

              readStream.on('error', (error) => {
                // console.error(`Error reading chunk ${chunkIndex} for file ${fileId}:`, error);
                rejectChunk(error);
              });
            })
              .then(() => processChunk(chunkIndex + 1))
              .catch(reject);
          } else {
            console.warn(`Chunk ${chunkIndex} does not exist for file ${fileId}, skipping...`);
            processChunk(chunkIndex + 1);
          }
        };

        processChunk(start)
          .then(() => {
            writeStream.on('finish', () => {
              // console.log(`All chunks merged successfully for file ${fileId}`);
              valid();
            });
          })
          .catch((error) => {
            writeStream.destroy();
            console.error(`Error during merging process for file ${fileId}:`, error);
            reject(error);
          });

        writeStream.on('error', (error) => {
          console.error(`Error writing to merged file for file ${fileId}:`, error);
          reject(error);
        });
      } catch (error) {
        console.error(`Error during merging process for file ${fileId}:`, error);
        reject(error);
      }
    });
  }

}

/** BT-7: the temporary file of the join job `jobKey` beside `target`, or null when the id is not a plain name. */
export function joiningTempFor(target: string, jobKey?: string): string | null {
  if (!target || !jobKey || !/^[A-Za-z0-9_-]{1,64}$/.test(jobKey)) return null;
  return join(dirname(target), `.${basename(target)}.joining-job${jobKey}`);
}

/** Removes `file` if it is there; answers whether it was. Other errors are passed on. */
async function removeIfPresent(file: string): Promise<boolean> {
  try {
    await fsPromises.unlink(file);
    return true;
  } catch (error) {
    if (error?.code === 'ENOENT') return false;
    throw error;
  }
}
