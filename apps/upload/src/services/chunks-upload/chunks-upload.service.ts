import { BadRequestException, ConflictException, ForbiddenException, HttpException, Inject, Injectable, InternalServerErrorException, OnModuleInit, Optional, PayloadTooLargeException, ServiceUnavailableException, UnprocessableEntityException } from '@nestjs/common';
import { UploadService } from '../../upload.service';
import { ChunkStatus, MergeChunksReq, UploadJob, UploadResponce, uploadStatusSet } from '../../interfaces/chunk.interface';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { Queue } from 'bull';
import { InjectQueue } from '@nestjs/bull';
import { resolve } from 'path';
import { ConfigService } from '@nestjs/config';
import { promises as fsPromises } from 'fs';
import { LogService } from '@app/global/utility/log/log.service';
import { UtilityService } from '../utility/utility.service';
import { DbService } from '@app/global/db/pg/db.service';
// import { AlphaQueueService } from '@app/alpha-queue';
import { QueueManageService } from '../queue-manage/queue-manage.service';
import { arrivingPartNumber, chunkDirFor, chunkFileFor, isArrivingPartFile, isChunkNumber, isOptionalIdSegment, isSafeChunkIdentifier, isSafeIdSegment, isUploadFileType, isUploadName, resolveUploadDocPath } from '../../utility/upload-paths';
import {
    DAY_MS, PartsCheck, checkParts, isPartChecksum, lastPartActivity, listHeldParts, partsRetentionDays, removePartChecksum, sha256OfFile,
    writePartChecksum,
} from '../../utility/upload-parts';
import { CaseAccessGateService } from '@app/global/case-access';
import {
    UPLOAD_JOBS_MAX, UploadCaller, assertCanUseUploadJobs, assertUploadCaseAccess, assertUploadJobsAccess, assertUploadWithinLimit, uploadJobIds,
} from '../../auth/upload-access';
import { assertUploadAllowed, dbModulePermissionReader } from '@app/global/utility/module-permission/module-permission';
import { DOCS_SERVICE_KEYS, assertCaseKeys, isReplaceTarget } from '@app/global/utility/module-permission/case-keys';
import { UploadRunsService } from '../upload-runs/upload-runs.service';
import { track } from '../upload-runs/upload-runs';
import { UploadRecordsService } from '../upload-records/upload-records.service';
import { DiskSpaceGuard, UploadSizeLimits, readUploadSizeLimits, sizeWords, statfsFreeBytes } from '../../utility/upload-size-limits';

/**
 * Who opened an upload with /status, and the document path it merges into: Redis
 * `upload-owner/<identifier>` (no `file:` / `chunk/` key can spell it), kept as long as the chunk list.
 */
const UPLOAD_OWNER_TTL = 48 * 3600;
/**
 * `upload-complete/<identifier>`: set once by the complete-upload that starts the last join (P0-F2), for a day. The parts
 * cleaner never removes the parts of an upload that holds it (UploadCleanerService).
 */
export const UPLOAD_COMPLETE_PREFIX = 'upload-complete/';
const UPLOAD_COMPLETE_TTL = 24 * 3600;
interface UploadOwner { u: string; c: string; p: string; }

/** BT-6: a number the caller sent (a size or a count); absent or not a number is left to the existing checks. */
function isAnnounced(value: unknown): boolean {
    return value !== undefined && value !== null && String(value).trim() !== '' && Number.isFinite(Number(value));
}

@Injectable()
export class ChunksUploadService {
    // Keyed by the client's identifier: no prototype, so '__proto__' or 'constructor' is a plain key
    // and cannot swap the map's prototype or read Object.prototype members as chunk state.
    // `<identifier>` holds an upload's chunk list and `obj/<identifier>` its chunk object (the merge
    // path): an identifier never holds '/', so no identifier (e.g. another user's 'obj_<id>') can
    // name, overwrite or read another upload's chunk object.
    private chunkSet: Record<string, any> = Object.create(null);
    private groupSize = 10
    private readonly tempUploadPath = this.upld.tempChunkPath;
    // BT-6: the server's own size limits (settings UPLOAD_MAX_FILE_BYTES, UPLOAD_MAX_PART_BYTES, UPLOAD_MAX_PARTS,
    // UPLOAD_MIN_FREE_BYTES; read once) and the free-space check every part and join makes.
    private uploadSizeLimits?: UploadSizeLimits;
    diskSpace = new DiskSpaceGuard(statfsFreeBytes, Date.now, 5_000,
        error => this.logService?.error(`disk space could not be read: ${(error as any)?.message ?? error}`, 'upload/disk-space'));
    constructor(private readonly upld: UploadService, private readonly redisDbService: RedisDbService,
        private readonly logService: LogService,
        @InjectQueue('file-merge') private fileMergeQueue: Queue,
        @InjectQueue('sequence-file-merge') private sequenceMergeQueue: Queue,
        @InjectQueue('fileocr-process') private fileocrQueue: Queue,
        @InjectQueue('convert') private convertQueue: Queue,
        // @Inject('demo-queue') private demoQueue: AlphaQueueService,
        private config: ConfigService,
        private utility: UtilityService
        // , private db: DbService
        , private queueManage: QueueManageService
        , private readonly db: DbService
        , private readonly gate: CaseAccessGateService
        // Admin > Processes: one run per upload batch (upload plan 2026-12-17, D4); optional so older wiring works.
        , @Optional() private readonly runs?: UploadRunsService
        // Upload records (2026-12-17, UPLOAD_RECORDS_ENABLED): absent or off, nothing below changes.
        , @Optional() private readonly records?: UploadRecordsService
    ) {
        this.fileMergeQueue.on('error', (error) => {
            // throw new Error('Error in file merge queue: ' + error);
            // console.log(`MERGE ACTIVE JOB FOR FAILED  failed. Error: `, error);
        });
        this.fileMergeQueue.on('completed', (job, result) => {
            // console.log(`MERGE ACTIVE JOB FOR COMPLETE ${job.id} completed nUPid ${job?.data?.nUPid}. Result: ${JSON.stringify(result)}`);
            this.onDecreaseJob(job);
        });
        this.fileMergeQueue.on('failed', (job, err) => {
            // console.log(`MERGE ACTIVE JOB FOR FAILED  failed. Error: `, job, err);
            if (job.attemptsMade >= Number(job.opts?.attempts ?? 1)) {
                this.onDecreaseJob(job);
                // Admin > Processes: the file could not be saved, after every attempt.
                track(() => this.runs?.fileFailed(job?.data?.nUPid, job?.data?.identifier, 'The file could not be saved.',
                    { name: job?.data?.cFilename || undefined }));
            }
        });
        this.fileMergeQueue.on('active', (job) => {
            // console.log(`MERGE ACTIVE JOB FOR ACTIVE ${job.id} started processing.`);
        });
        // Monitor queue events
        this.fileMergeQueue.on('waiting', (jobId) => {
            console.log(`MERGE Job ${jobId} is waiting`);
        });
        this.fileMergeQueue.on('stalled', (job) => {
            console.log(`MERGE Job ${job.id} has stalled`);
        });
        this.fileMergeQueue.on('progress', (job, progress) => {
            console.log(`MERGE Job ${job.id} progress: ${progress}%`);
        });
        console.log('\n\r\n\r\n\r\n\rChunk upload service initialized.');

        // this.onInit();

    }



    async onModuleInit() {
        await this.clearQueue();
    }

    async onInit() {
        // let jobs = await this.fileMergeQueue.getJobs(['active', 'waiting', 'delayed', 'completed', 'failed']);
        // console.log('\n\r\n\r iunited', jobs)
    }

    async checkExistingChunks(identifier: string, nUPid: string, nCaseid: string, cPath: string, cTotal: string, caller: UploadCaller, nUDid?: string): Promise<ChunkStatus> {
        // identifier and nUPid name log folders; nCaseid names the case folder made below; cPath is
        // kept and later appended to by the merge (FileMergeProcessor). All must stay in place.
        if (!isSafeChunkIdentifier(identifier) || !isOptionalIdSegment(nUPid) || !isSafeIdSegment(nCaseid)
            || !resolveUploadDocPath(this.config.get('ASSETS'), cPath, nCaseid)) {
            throw new BadRequestException('Invalid upload identifier, case or path');
        }
        // cPath is doc/case<nCaseid>/...: the caller must be a global admin or an active member of that
        // case, and the upload job (nUPid) must be one of its jobs. Then the caller owns the identifier:
        // only they may add chunks to it or complete it, and only into this path.
        // Upload records on: the page may name the upload file (nUDid); it must then be a file of that batch in that case.
        // Off, nUDid is not looked at and the check is exactly as before.
        const recordFile = this.records?.enabled && nUDid ? nUDid : null;
        if (recordFile && (!nUPid || !isSafeIdSegment(recordFile))) throw new BadRequestException('Invalid upload file');
        await assertUploadCaseAccess(this.db, caller?.userId, recordFile
            ? { nCaseid, nUPids: [nUPid], nUDids: [recordFile] }
            : { nCaseid, nUPids: [nUPid] });
        await assertUploadWithinLimit(this.gate, this.db, caller?.userId, { nCaseid });
        // UL then UM (blocked only when denied and switched on), before the owner claim, the folder and any chunk state.
        await assertUploadAllowed(dbModulePermissionReader(this.db), caller.userId, nCaseid);
        // BT-6: an upload of more parts than the size limit allows is not opened.
        if (/^\d+$/.test(String(cTotal ?? '').trim()) && Number(cTotal) > this.sizeLimits.maxParts) {
            this.logService.info(`status refused: ${cTotal} parts, the limit is ${this.sizeLimits.maxParts}`, `upload/${nUPid}/${identifier}`);
            throw new PayloadTooLargeException(sizeWords.parts(this.sizeLimits));
        }
        if (recordFile) await this.refuseEnded(recordFile);
        await this.claimUpload(caller, identifier, nCaseid, cPath);
        if (recordFile) {
            const records = this.records!;
            records.later('remember upload file', () => records.remember(identifier, { nCaseid, nUPid, nUDid: recordFile }));
        }
        let MaxChunks = -1;
        try {
            MaxChunks = await this.redisDbService.getMaxFromList(this.upld.redisKey + identifier);
            MaxChunks = isNaN(MaxChunks) ? -1 : MaxChunks;
            MaxChunks = (MaxChunks - 10) > 0 ? (MaxChunks - 10) : 0
        } catch (error) {
            console.error('Error fetching max chunks:', error);
        }

        const finalPath = resolve(this.config.get('ASSETS'), 'doc', `case${nCaseid}`);

        try {
            await fsPromises.mkdir(finalPath, { recursive: true });
        } catch (error) {
            console.error("Error creating directory:", error);
        }

        /* this.redisDbService.setValue(`file:${identifier}`, JSON.stringify({
             "maxChunk": MaxChunks >= 0 ? MaxChunks : 0,
             "totalChunks": parseInt(cTotal),
             "path": cPath
         }), 24 * 3600);
 
         if (!this.chunkSet[identifier]) {
             this.chunkSet[identifier] = await this.redisDbService.getChunkSet(identifier)
         }*/

        // (The group-join bookkeeping kept here, `file:<id>` and its in-memory copy, went with group joining: item 4.)

        // Phase 1, item 4: the parts the server holds, so a page can send only the others. Left out when they cannot be
        // read (the page then sends every part again, which is safe: a part sent again replaces the earlier copy).
        let parts: number[] | undefined;
        try {
            parts = [...(await listHeldParts(chunkDirFor(identifier))).keys()];
        } catch (error) {
            this.logService.error(`status: could not list the parts held: ${error?.message ?? error}`, `upload/${nUPid}/${identifier}`);
        }

        // Owner decision D2: until when the parts are kept (last part or checksum that arrived + the retention, the
        // folder's own time when it holds none). Left out when the server holds no folder for the upload (nothing to keep)
        // or it cannot be read.
        let expiresAt: string | undefined;
        try {
            const last = await lastPartActivity(chunkDirFor(identifier));
            if (last !== null) expiresAt = new Date(last + partsRetentionDays(this.config.get('UPLOAD_PARTS_RETENTION_DAYS')) * DAY_MS).toISOString();
        } catch (error) {
            this.logService.error(`status: could not read when the parts expire: ${error?.message ?? error}`, `upload/${nUPid}/${identifier}`);
        }

        this.logService.info(`File Upload Started  \n totalChunks=${parseInt(cTotal)}, path=${cPath}`, `upload/${nUPid}/${identifier}`);
        return { max: MaxChunks, msg: 1, parts, ...(expiresAt ? { expiresAt } : {}) };
    }

    async saveChunk(file: Express.Multer.File, body: any, caller: UploadCaller): Promise<UploadResponce> {
        // Phase 1, item 4: multer wrote the part as `<n>.<random>.part` in the upload's folder. It becomes part `<n>` only
        // once this request is accepted, so a part is there whole or not at all, and a part sent again replaces the
        // earlier copy. A refused request leaves nothing behind. Nothing is joined until complete-upload.
        // G1: with a `checksum` field (SHA-256 of the part, 64 lower-case hex), the part is hashed before it is kept: a
        // part that does not match is refused (422) and the page sends it again; one that matches is kept with its
        // checksum beside it (`<n>.sha256`), which the join checks again. Without one, the part is kept as before.
        try {
            if (!file || !body.identifier || !body.chunkNumber) {
                await this.discardArrivingPart(file);
                return { m: -1, i: body.chunkNumber };
            }
            // multer already refused unsafe values before writing; a duplicate field sent after the
            // file would change them now, and they name log folders and Redis keys from here on.
            if (!isSafeChunkIdentifier(body.identifier) || !isChunkNumber(body.chunkNumber) || !isOptionalIdSegment(body.nUPid)
                || (body.checksum !== undefined && !isPartChecksum(body.checksum))) {
                throw new BadRequestException('Invalid upload chunk');
            }
            // multer's chunk gate passed for the identifier the file was written under; same rule on the final value.
            await this.assertChunkWriter(caller, body.identifier);
            const chunkNumber = Number(body.chunkNumber);
            // The file must be this part, still arriving, in this upload's own folder.
            if (arrivingPartNumber(body.identifier, file.path) !== chunkNumber) {
                throw new BadRequestException('Invalid upload chunk');
            }
            // BT-6: a part beyond the size limit's parts, a part larger than the part limit, or any part while the disk is
            // short of the space it must keep free is refused, and the arriving copy removed (below).
            const limits = this.sizeLimits;
            if (chunkNumber >= limits.maxParts) throw new PayloadTooLargeException(sizeWords.parts(limits));
            if (typeof file.size === 'number' && file.size > limits.maxPartBytes) throw new PayloadTooLargeException(sizeWords.part(limits));
            if (!(await this.diskSpace.hasRoom(this.diskSpaceDir(), limits.minFreeBytes))) {
                this.logService.info(`chunk ${chunkNumber} refused: the disk is short of space`, `upload/${body.nUPid}/${body.identifier}`);
                throw new HttpException(sizeWords.disk, 507);
            }
            const checksum: string | undefined = body.checksum;
            if (checksum !== undefined) {
                let arrived: string;
                try {
                    arrived = await sha256OfFile(file.path);
                } catch (error) {
                    this.logService.error(`chunk ${chunkNumber} could not be checked: ${error?.message ?? error}`, `upload/${body.nUPid}/${body.identifier}`);
                    throw new ServiceUnavailableException('Could not keep this part. Send it again.');
                }
                if (arrived !== checksum) {
                    this.logService.info(`chunk ${chunkNumber} arrived damaged: sha256 ${arrived}, sent with ${checksum}`, `upload/${body.nUPid}/${body.identifier}`);
                    throw new UnprocessableEntityException('This part arrived damaged. Send it again.');
                }
            }
            const dir = chunkDirFor(body.identifier);
            try {
                // A checksum kept for an earlier copy goes first: what is kept beside a part always describes the part held.
                await removePartChecksum(dir, chunkNumber);
                await fsPromises.rename(file.path, chunkFileFor(body.identifier, chunkNumber));
                if (checksum !== undefined) await writePartChecksum(dir, chunkNumber, checksum);
            } catch (error) {
                this.logService.error(`chunk ${chunkNumber} could not be kept: ${error?.message ?? error}`, `upload/${body.nUPid}/${body.identifier}`);
                throw new ServiceUnavailableException('Could not keep this part. Send it again.');
            }
        } catch (error) {
            await this.discardArrivingPart(file);
            throw error;
        }
        // Admin > Processes: a long transfer is still going (one write a minute at most).
        track(() => this.runs?.touch(body.nUPid));

        this.logService.info(`chunk receive ${body.chunkNumber}`, `upload/${body.nUPid}/${body.identifier}`);
        // Only feeds status's old `max`; not awaited, and a Redis error here must not end the process (unhandled rejection).
        this.redisDbService.pushAndTrimList(this.upld.redisKey + body.identifier, parseInt(body.chunkNumber), 48 * 3600).catch(() => undefined);
        return { m: 1, i: body.chunkNumber };
    }

    /** Removes a part that was still arriving when its request was refused (only such a file, only in the chunk root). */
    private async discardArrivingPart(file: Express.Multer.File | undefined): Promise<void> {
        if (!file || !isArrivingPartFile(file.path)) return;
        try {
            await fsPromises.unlink(file.path);
        } catch {
            // gone already
        }
    }

    /*
        private getEndChunk(chunkSet: number[], startChunk: number, groupSize: number): number {
            if (!chunkSet.length) return 0;
            if (chunkSet.length > groupSize) {
                return startChunk + groupSize - 1;
            } else {
                return chunkSet[chunkSet.length - 1];
            }
        }*/

    getMinChunk(arr) {
        return Math.min(...arr);
    }

    getMaxChunk(arr) {
        if (!arr.length) return null;
        // return Math.max(...arr);
        // Sort the array first
        arr.sort((a, b) => a - b);

        // Initialize variables to track the maximum sequence
        let maxSeq = arr[0];

        // Loop through the sorted array
        for (let i = 1; i < arr.length; i++) {
            // If current element is one more than the previous, it's sequential
            if (arr[i] === arr[i - 1] + 1) {
                maxSeq = arr[i];
            } else {
                // Sequence is broken, stop the search
                break;
            }
        }

        return maxSeq;
    }

    removeFirstSequence(arr) {
        // Sort a copy of the array to find the sequence without altering the original
        const sortedArr = [...arr].sort((a, b) => a - b);

        // Find the first sequential series
        const sequence = [sortedArr[0]];
        for (let i = 1; i < sortedArr.length; i++) {
            if (sortedArr[i] === sortedArr[i - 1] + 1) {
                sequence.push(sortedArr[i]);
            } else {
                break;
            }
        }

        // Filter out only the elements in the identified sequence from the original array
        const result = arr.filter(num => !sequence.includes(num));

        return result;
    }

    async completeUpload(body: MergeChunksReq, caller: UploadCaller) {
        console.log('UPLOAD COMPLETE');
        // MergeProcessor builds `doc/case<nCaseid>/<name>.<filetype>` from these, removes the
        // identifier's chunk folder, and hands that path to s3cmd on a shell command line.
        if (!isSafeChunkIdentifier(body?.identifier) || !isOptionalIdSegment(body.nUPid) || !isSafeIdSegment(body.nCaseid)
            || !isUploadName(body.name) || !isUploadFileType(body.filetype)) {
            throw new BadRequestException('Invalid upload identifier, case, name or file type');
        }
        // The merge files the document under nSectionid / nBundleid, or replaces nBundledetailid, and
        // updates the nUPid / nUDid upload rows (et_upload_updatefileinfo acts on those ids in any case):
        // the caller must be allowed on nCaseid and every one of them must be in it.
        await assertUploadCaseAccess(this.db, caller?.userId, {
            nCaseid: body.nCaseid, nSectionid: body.nSectionid, nBundleid: body.nBundleid,
            nBundledetailids: [body.nBundledetailid], nUPids: [body.nUPid], nUDids: [body.nUDid],
        });
        await assertUploadWithinLimit(this.gate, this.db, caller?.userId, { nCaseid: body.nCaseid });
        // UL then UM again at completion (a role or switch change after /status applies), before Redis, queue or SP.
        await assertUploadAllowed(dbModulePermissionReader(this.db), caller.userId, body.nCaseid);
        // Documents card S2 (owner D4 (a)): replacing a document (nBundledetailid named) also needs View case and Replace
        // duplicate documents on in the case (a super admin always has them), before Redis, queue or SP.
        if (isReplaceTarget(body.nBundledetailid)) {
            await assertCaseKeys(this.db, body.nCaseid, caller.userId, [DOCS_SERVICE_KEYS.REPLACE_DUPLICATES]);
        }
        // Only the caller who opened the identifier, and only into the path it was opened for (the
        // chunks were appended there; the final merge verifies and stores the path built above).
        const owner = await this.uploadOwner(body.identifier);
        if (!owner || owner.u !== caller.userId || owner.p !== `doc/case${body.nCaseid}/${body.name}.${body.filetype}`) {
            throw new ForbiddenException('This upload was not opened by you for this file');
        }
        body.nMasterid = caller.userId;
        const fileId = body.identifier;
        // Upload records on: a file cancelled or expired (Cancel remaining upload, the cleaner) is not assembled.
        if (this.records?.enabled) await this.refuseEnded(body.nUDid);
        // BT-6: a file announced over the size limit, or of more parts than it allows, is not assembled (nothing claimed).
        const limits = this.sizeLimits;
        if (isAnnounced(body.totalChunks) && Number(body.totalChunks) > limits.maxParts) {
            throw new PayloadTooLargeException(sizeWords.parts(limits));
        }
        if (isAnnounced(body.filesize) && Number(body.filesize) > limits.maxFileBytes) {
            this.logService.info(`complete-upload refused: ${body.filesize} bytes, the limit is ${limits.maxFileBytes}`, `upload/${body.nUPid}/${body.identifier}`);
            throw new PayloadTooLargeException(sizeWords.file(limits));
        }

        // Upload redesign Phase 1, P0-F2: an upload is completed once. A repeat (a lost answer retried, a second tab) or
        // two at the same moment queue nothing more and do not count the file again in its batch.
        const claimKey = `${UPLOAD_COMPLETE_PREFIX}${fileId}`;
        let first: boolean;
        try {
            first = await this.redisDbService.setValueIfAbsent(claimKey, String(caller.userId), UPLOAD_COMPLETE_TTL);
        } catch (error) {
            this.logService.error(`complete-upload: could not record the completion: ${error?.message ?? error}`, `upload/${body.nUPid}/${fileId}`);
            throw new ServiceUnavailableException('Could not start assembling the file. Try again.');
        }
        if (!first) {
            this.logService.info(`complete-upload repeated: already started, nothing queued`, `upload/${body.nUPid}/${fileId}`);
            return { msg: 1, value: 'Merge already started' };
        }

        // Phase 1, item 4: the file is joined once, from the parts on disk (they, not Redis or memory, are the record of
        // what arrived, so a restart of this service or of Redis loses nothing): every part must be there and they must
        // add up to the announced size. Otherwise 409 names the missing parts, nothing is queued or counted, and the claim
        // is released so the upload can be completed once they are sent.
        let check: PartsCheck;
        try {
            check = checkParts(await listHeldParts(chunkDirFor(fileId)), body.totalChunks, body.filesize);
        } catch (error) {
            this.logService.error(`complete-upload: could not read the parts: ${error?.message ?? error}`, `upload/${body.nUPid}/${fileId}`);
            await this.releaseCompletion(claimKey);
            throw new ServiceUnavailableException('Could not start assembling the file. Try again.');
        }
        if (!check.ok) {
            this.logService.info(`complete-upload refused: ${check.message} ${JSON.stringify(check.missing)}`, `upload/${body.nUPid}/${fileId}`);
            await this.releaseCompletion(claimKey);
            throw new ConflictException({ statusCode: 409, error: 'Conflict', message: check.message, missing: check.missing });
        }
        // BT-6: the parts held, whatever was announced, must be within the limit, and the disk must have room for the joined
        // copy on top of the space it keeps free. Otherwise nothing is queued and the claim is released.
        if (check.bytes > limits.maxFileBytes) {
            this.logService.info(`complete-upload refused: the parts hold ${check.bytes} bytes, the limit is ${limits.maxFileBytes}`, `upload/${body.nUPid}/${fileId}`);
            await this.releaseCompletion(claimKey);
            throw new PayloadTooLargeException(sizeWords.file(limits));
        }
        if (!(await this.diskSpace.hasRoom(this.diskSpaceDir(), limits.minFreeBytes, check.bytes))) {
            this.logService.info(`complete-upload refused: no room to join ${check.bytes} bytes`, `upload/${body.nUPid}/${fileId}`);
            await this.releaseCompletion(claimKey);
            throw new HttpException(sizeWords.disk, 507);
        }

        try {
            await this.sequenceMergeQueue.add({
                body: body, nUPid: body.nUPid, startChunk: 0, endChunk: check.total - 1, total: check.total, strict: true,
                expectedBytes: check.bytes, fileId: fileId, nMasterid: body.nMasterid, path: owner.p,
            }, { removeOnComplete: true, removeOnFail: true, timeout: 1000 * 60 * 60 * 1, attempts: 3, backoff: 1000 * 60 * 5 });
        } catch (error) {
            // Not queued: the claim is released and the parts kept, so the page's retry starts it.
            this.logService.error(`complete-upload: the join could not be queued: ${error?.message ?? error}`, `upload/${body.nUPid}/${fileId}`);
            await this.releaseCompletion(claimKey);
            throw new ServiceUnavailableException('Could not start assembling the file. Try again.');
        }
        if (this.records?.enabled && body.nUPid) {
            const records = this.records;
            const ref = { nCaseid: body.nCaseid, nUPid: body.nUPid };
            const nUDid = isSafeIdSegment(body.nUDid) ? body.nUDid : null;
            records.later('record received', () => records.audit(ref,
                [{ cAction: 'uploaded', nUDid, jDetails: { step: 'received', cName: body.cFilename, nBytes: check.bytes, nParts: check.total } }],
                { nMasterid: caller.userId, cSource: 'upload-page' }));
            if (nUDid) records.later('remember upload file', () => records.remember(fileId, { ...ref, nUDid }));
        }
        try {
            const total = await this.redisDbService.countInc(`task:${body.nUPid}:count`);
            this.logService.info(`INC ${body.nUPid} COUNT ${total}`, `upload/notification`);

        } catch (error) {

        }
        try {
            this.redisDbService.deleteChunks(fileId);
        } catch (error) {
        }

        try {
            delete this.chunkSet[`obj/${fileId}`];
            delete this.chunkSet[fileId];
        } catch (error) {
        }
        /* const fileId = body.identifier;
         const start = this.chunkSet[fileId][0];
         const end = this.getEndChunk(this.chunkSet[fileId], start, this.groupSize);
         this.chunkSet[fileId] = [];
         const chunkObj = JSON.parse(await this.redisDbService.getValue(`file:${fileId}`));
         chunkObj.maxChunk = end;
         this.redisDbService.setValue(`file:${fileId}`, JSON.stringify(chunkObj), 24 * 3600);
 
         delete this.chunkSet[fileId];
         await this.sequenceMergeQueue.add({ body: body, nUPid: body.nUPid, startChunk: start, endChunk: end, fileId: fileId, nMasterid: body.nMasterid }, { removeOnComplete: true, removeOnFail: true, timeout: 1000 * 60 * 60 * 1, attempts: 3, backoff: 1000 * 60 * 5 }); //
 
         this.logService.info(`upload complete `, `upload/${body.nUPid}/${fileId}`);*/
        // Admin > Processes: the file arrived; putting it together and checking it follow in the batch's run.
        track(() => this.runs?.fileSent(body.nUPid, {
            identifier: body.identifier, name: body.cFilename || `${body.name}.${body.filetype}`, nCaseid: body.nCaseid,
            nSectionid: body.nSectionid ?? null, nBundleid: body.nBundleid ?? null, nMasterid: caller.userId,
            convert: !!body.bIsconvert && body.converttype !== 'N', ocr: !!body.bIsocr,
        }));
        return { msg: 1, value: 'Merge started...' };
    }

    /**
     * The chunk gate (multer destination and saveChunk): 403 unless the signed-in caller opened
     * `identifier` with /status. Clients always call /status first and reuse the identifier (legacy
     * `${file.name}_${uuid}`, venue uuid), so no legitimate chunk comes without it.
     */
    /** Upload records on: 409 when the upload file was cancelled (X) or has expired (E); nothing is claimed or queued. */
    private async refuseEnded(nUDid: unknown): Promise<void> {
        const ended = await this.records?.endedStatus(nUDid);
        if (ended === 'X') throw new ConflictException({ statusCode: 409, error: 'Conflict', code: 'cancelled', message: 'This upload was cancelled. It is not sent any more.' });
        if (ended === 'E') throw new ConflictException({ statusCode: 409, error: 'Conflict', code: 'expired', message: 'This upload has expired and its parts were removed. Upload the file again.' });
    }

    /** Frees an upload's completion claim so complete-upload can start it again (it expires after a day anyway). */
    /** BT-6: the size limits, read from the settings once. */
    private get sizeLimits(): UploadSizeLimits {
        return this.uploadSizeLimits ??= readUploadSizeLimits(key => this.config.get(key));
    }

    /** BT-6: a folder on the disk that holds the parts and the joined files. */
    private diskSpaceDir(): string {
        return resolve(this.config.get('ASSETS') ?? '.');
    }

    private async releaseCompletion(claimKey: string): Promise<void> {
        try {
            await this.redisDbService.deleteValue(claimKey);
        } catch {
            // expires after UPLOAD_COMPLETE_TTL
        }
    }

    async assertChunkWriter(caller: UploadCaller, identifier: unknown): Promise<void> {
        const owner = await this.uploadOwner(identifier);
        if (!owner || !caller || owner.u !== caller.userId) {
            throw new ForbiddenException('Open this upload with /status first');
        }
    }

    /** Records the caller as the owner of `identifier` (refused when another user opened it). */
    private async claimUpload(caller: UploadCaller, identifier: string, nCaseid: string, cPath: string): Promise<void> {
        const owner = await this.uploadOwner(identifier);
        if (owner && owner.u !== caller.userId) {
            throw new ForbiddenException('This upload belongs to another user');
        }
        try {
            await this.redisDbService.setValue(this.uploadOwnerKey(identifier),
                JSON.stringify({ u: caller.userId, c: String(nCaseid).toLowerCase(), p: cPath }), UPLOAD_OWNER_TTL);
        } catch (error) {
            throw new InternalServerErrorException('Could not record the upload');
        }
    }

    private uploadOwnerKey(identifier: string): string {
        return `upload-owner/${identifier}`;
    }

    private async uploadOwner(identifier: unknown): Promise<UploadOwner | null> {
        if (!isSafeChunkIdentifier(identifier)) return null;
        let raw: unknown;
        try {
            raw = await this.redisDbService.getValue(this.uploadOwnerKey(identifier));
        } catch (error) {
            throw new InternalServerErrorException('Could not check the upload');
        }
        if (typeof raw !== 'string') return null;
        try {
            const owner = JSON.parse(raw);
            return owner && typeof owner.u === 'string' && typeof owner.p === 'string' ? owner : null;
        } catch {
            return null;
        }
    }

    async clearQueue() {
        await this.fileMergeQueue.clean(0, 'completed');
        await this.fileMergeQueue.clean(0, 'wait');
        await this.fileMergeQueue.clean(0, 'active');
        await this.fileMergeQueue.clean(0, 'delayed');
        await this.fileMergeQueue.clean(0, 'failed');

        // OCR hand-offs (2f) are kept when waiting, waiting to retry or being sent: each belongs to a file that is
        // already stored, and dropping it here meant that file was never made searchable. One sent twice is safe:
        // et_ocr3_start refuses a file already waiting for OCR or being read. Old 2.0 jobs left in this queue are
        // ignored by OcrReadProcessor.
        await this.fileocrQueue.clean(0, 'completed');
        await this.fileocrQueue.clean(0, 'failed');

        await this.convertQueue.clean(0, 'completed');
        await this.convertQueue.clean(0, 'wait');
        await this.convertQueue.clean(0, 'active');
        await this.convertQueue.clean(0, 'delayed');
        await this.convertQueue.clean(0, 'failed');

        console.log('All jobs cleared.');
    }

    async setUploadStatus(body: uploadStatusSet, caller: UploadCaller) {
        // Task 20: the status is written for nUPid whatever case it is in, so before the write the caller must be
        // allowed on that job's case (assertCanUseUploadJobs, the rule of /status). No job or no total: no write, as before.
        if (body?.nTotal && body?.nUPid) {
            const ids = uploadJobIds([body.nUPid]);
            if (!ids) throw new BadRequestException('An upload job id is required');
            await assertCanUseUploadJobs(this.db, this.gate, caller?.userId, ids);
        }
        // SEC-U1, as well: any upload job named must be of a case the caller may use on an active account, before Redis is touched.
        await assertUploadJobsAccess(this.db, this.gate, caller?.userId, [body?.nUPid]);
        try {
            if (body.nTotal && body.nUPid) {
                this.redisDbService.setValue(`file:status:${body.nUPid}`, JSON.stringify(body), 24 * 3600);
            }
        } catch (error) {
        }
        // Admin > Processes: the batch's run starts (upload plan 2026-12-17, D4), after the access checks above.
        if (body?.nTotal && body?.nUPid) track(() => this.runs?.batchStarted(body.nUPid, body.nTotal, caller.userId));
        // Upload records on: the batch is recorded as started (in its own case, read from the database), not awaited.
        if (this.records?.enabled && body?.nTotal && body?.nUPid) {
            const records = this.records;
            const nUPid = String(body.nUPid);
            const nTotal = Number(body.nTotal);
            records.later('record batch started', async () => {
                const nCaseid = await records.caseOfBatch(nUPid);
                if (!nCaseid) return records.warn(`batch ${nUPid}: no case found, start not recorded`);
                await records.audit({ nCaseid, nUPid }, [{ cAction: 'uploaded', jDetails: { step: 'batch_started', nTotal } }],
                    { nMasterid: caller.userId, cSource: 'upload-page' });
            });
        }

        // const res = await this.queueManage.createElasticTask(body);

        return { msg:1 } // res ? 1 : -1
    }

    async uploadJob(body: UploadJob, caller: UploadCaller) {
        // Task 20: every job the list names (a non-empty nUPid) is cleared below whatever case it is in, so before any
        // Redis call the caller must be allowed on every one (assertCanUseUploadJobs); one refused job refuses all. A
        // list that is too long, holds a non-object or a malformed id is a 400; a list naming no job does nothing, as before.
        const named = Array.isArray(body?.jUPids) ? body.jUPids : [];
        if (named.length > UPLOAD_JOBS_MAX || !named.every((e) => !!e && typeof e === 'object' && !Array.isArray(e))) {
            throw new BadRequestException('Upload job ids are required');
        }
        const ids = uploadJobIds(named.map((e) => e.nUPid).filter((id) => !!id));
        if (!ids) throw new BadRequestException('Upload job ids are required');
        if (ids.length) await assertCanUseUploadJobs(this.db, this.gate, caller?.userId, ids);
        // SEC-U1, as well: every upload job named must be of a case the caller may use on an active account, before Redis is touched.
        await assertUploadJobsAccess(this.db, this.gate, caller?.userId, Array.isArray(body?.jUPids) ? body.jUPids.map((e) => e?.nUPid) : []);

        try {
            const list = body.jUPids;
            list.forEach(async (e) => {
                // Admin > Processes: the page has nothing left to send for this batch.
                if (e?.nUPid) track(() => this.runs?.pageDone(e.nUPid, e));
                // e.cStatus = 'C';
                if (e.nTotal && e.nUPid) {
                    // this.redisDbService.setValue(`file:status:${e.nUPid}`, JSON.stringify(body), 24 * 3600);
                    this.redisDbService.deleteValue(`file:status:${e.nUPid}`);
                    const count = await this.redisDbService.count(`task:${e.nUPid}:count`);
                    this.logService.info(`UPLOAD JOB ${e.nUPid} COUNT ${count}`, `upload/notification`);
                    if (count == 0) {
                        this.sendNotificationForUpload(e.nUPid, body.nMasterid);
                    }
                }
            })
        } catch (error) {

        }

        return { msg: 1 }
    }




    async onDecreaseJob(job) {
        try {
            const nUPid = job.data.nUPid;
            // Decrement the Redis counter for this `taskid`
            if (nUPid) {
                const remainingJobs = await this.redisDbService.countDec(`task:${nUPid}:count`);
                this.logService.info(`DEC ${nUPid}  COUNT ${remainingJobs}`, `upload/notification`);
                // console.log('COUNTER', nUPid, remainingJobs)
                if (remainingJobs === 0) {
                    const status = await this.redisDbService.getValue(`file:status:${nUPid}`);
                    if (!status) {
                        this.sendNotificationForUpload(nUPid, job.data.nMasterid);
                    }
                }
            }
        } catch (error) {
        }
    }


    async sendNotificationForUpload(nUPid: string, nMasterid: string) {
        if (!nUPid) return;
        this.logService.report(`Notification send for ${nUPid}`, `upload/notification/${nUPid}`);
        try {
            await this.redisDbService.deleteChunks(`task:${nUPid}:count`);
        } catch (error) {
        }
        try {
            // This counter only measures merging; files may still need conversion, OCR and storage.
            // filecopyService announces successful, readable documents after the final storage copy.
            await this.redisDbService.deleteValue(`task:${nUPid}:count`)
        } catch (error) {
            this.logService.report(`FAILED  ${(error.message)}`, `upload/notification/${nUPid}`, 'E');
            console.log(error);
        }
    }



}
