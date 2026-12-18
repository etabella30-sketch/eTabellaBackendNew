import { Injectable, Optional, Scope } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';

import * as yauzl from 'yauzl';
import { v4 as uuidv4 } from 'uuid';
import * as async from 'async';
import * as fs from 'fs';
import { Readable } from 'stream';
import { pipeline } from 'stream/promises';
import * as path from 'path';
import { VerifypdfService } from '../verifypdf/verifypdf.service';
import { FileValidateResponse } from '../../interfaces/chunk.interface';
import { UpdatefileinfoService } from '../updatefileinfo/updatefileinfo.service';
import { UtilityService } from '../utility/utility.service';
import { jobDetail } from '../../interfaces/unzip.interface';
import { delay } from 'rxjs';
import { LogService } from '@app/global/utility/log/log.service';
import { ConvertService } from '../convert/convert.service';
import { OcrService } from '../ocr/ocr.service';
import { Queue } from 'bull';
import { InjectQueue } from '@nestjs/bull';
import { filecopyService } from '../filecopy/filecopy.service';
import { error } from 'console';
import { MovetoS3Service } from '../moveto-s3/moveto-s3.service';
import { resolveUploadDocPath } from '../../utility/upload-paths';
import { UploadRecordsService } from '../upload-records/upload-records.service';
import { CANCEL_CHECK_EVERY_MS, EntryHash, ZipRecords, unpackCancelledStop } from '../upload-records/zip-records';
import {
    checkEntryHeader, EntryLimiter, entryFailures, isNestedZip, isZipEntryRejected, isZipStopped, readZipLimits,
    unsafeEntryPath, ZipBudget, ZipEntryFailure, ZipEntryRejected, ZipLimits, ZipStopped, zipStops,
} from './zip-limits';

/** An entry's name as yauzl would decode it (UTF-8 flag, Info-ZIP Unicode path, else CP437; "\" read as "/"). */
function entryName(entry: any): string {
    if (typeof entry?.fileName === 'string') return entry.fileName;
    return (yauzl as any).getFileNameLowLevel(entry.generalPurposeBitFlag, entry.fileNameRaw ?? entry.fileName, entry.extraFields ?? [], false);
}

@Injectable()
export class ZipService {
    public zipFile: any;
    private queue: async.QueueObject<any>;
    public result: any = [];
    public files: any[] = [];
    public movedFiles = [];

    public totalTasks: number = 0;
    private completedTasks: number = 0;
    private failedTasks: number = 0;
    private pendingTasks: number = 0;
    intervalOfqueue: any;
    /** Called with each ZIP-REPORT: the upload batch's run in Admin > Processes shows it (upload plan 2026-12-17, D4). */
    public onReport?: (counts: { total: number; done: number; failed: number }) => void;
    // private readonly logApp: string = 'upload';
    zipUpdateBatch: number = this.config.get<number>('ZIP_STATUS_UPDATE_BATCH') || 200;
    /** ZIP safeguards in force (PLAN section 8, D6): from the environment, else the owner's defaults. */
    public limits: ZipLimits = readZipLimits(this.config);
    /** Entries refused from the table of contents: they get no document row. */
    public rejected: ZipEntryFailure[] = [];
    /** ZIP duplicates (2026-12-17e): files left out because a document of that name is already in their folder. */
    public skipped: { path: string }[] = [];
    /** The rows being unpacked (for the kept count of the report). */
    private entries: any[] = [];
    /** Every entry not unpacked, with its reason: the refused ones and those that failed while unpacking. */
    public failures: ZipEntryFailure[] = [];
    /** Set when the whole ZIP passed a limit while unpacking: entries not yet started are left alone. */
    public stopped: ZipStopped | null = null;
    /** Upload records of this ZIP (inactive when the records are off); made on first use. */
    private zipRecordsOf: ZipRecords | null = null;
    /** Upload records: how often a running ZIP asks whether its unpacking was cancelled. */
    public cancelCheckEveryMs = CANCEL_CHECK_EVERY_MS;
    /** Upload records: size and SHA-256 of entries written, by their path on disk. */
    private readonly entryHashes = new Map<string, { bytes: number; sha256: string }>();
    private budget: ZipBudget = { used: 0, max: this.limits.maxTotalBytes };
    private entryIndex: Map<string, any> | null = null;
    private entryIndexOf: any[] | null = null;
    constructor(private config: ConfigService, private readonly fileVerificationService: VerifypdfService, private readonly fileInfo: UpdatefileinfoService,
        private readonly utility: UtilityService, private readonly logService: LogService,
        private readonly convertService: ConvertService,
        private readonly ocrService: OcrService, private fileService: filecopyService,
        @InjectQueue('filecopy-process') private fileCopyQueue: Queue, private movetos3: MovetoS3Service,
        // Upload records (2026-12-17, UPLOAD_RECORDS_ENABLED): absent or off, nothing below changes.
        @Optional() private readonly records?: UploadRecordsService,
    ) {
        this.queue = async.queue(this.processTask.bind(this), 5)
    }

    openZipFile(zipPath: string): Promise<any> {
        return new Promise((resolve, reject) => {
            const options = { lazyEntries: true, autoClose: false, decodeStrings: false, validateEntrySizes: false };
            yauzl.open(`${this.config.get('ASSETS')}${zipPath}`, options as yauzl.Options, (err, zipfl) => {
                if (err) {
                    resolve(false);
                    return;
                }
                this.zipFile = zipfl;
                resolve(true);
            });
        });
    }

    /**
     * Reads the ZIP's table of contents. Stops before reading any entry when the ZIP has more entries
     * than allowed, and before unpacking anything when its files would unpack to more than the total
     * limit (ZipStopped). An entry that can never be unpacked (unsafe name, password, unknown method,
     * damaged header, bomb ratio) is left out and listed in `rejected`; the others carry on.
     */
    async readFiles(jobDetail?: jobDetail): Promise<any> {
        const files = [];
        this.rejected = [];
        this.failures = [];
        this.failedTasks = 0;
        let declaredTotal = 0;
        const entryCount = Number(this.zipFile?.entryCount ?? 0);
        if (entryCount > this.limits.maxEntries) throw zipStops.tooManyEntries(entryCount, this.limits);
        return new Promise((resolve, reject) => {
            this.zipFile.on('entry', (entry) => {
                const name = entryName(entry);
                if (!name.endsWith('/')) { // folders are made from the files' paths
                    const refusal: ZipEntryRejected | null = unsafeEntryPath(name) ? entryFailures.unsafePath() : checkEntryHeader(entry, this.limits);
                    if (refusal) {
                        this.reject(name, refusal, jobDetail);
                    } else {
                        files.push({ path: name, entry: entry });
                        declaredTotal += Number(entry.uncompressedSize) || 0;
                    }
                }
                this.zipFile.readEntry();
            });
            this.zipFile.on('end', () => {
                if (declaredTotal > this.limits.maxTotalBytes) {
                    reject(zipStops.tooLargeDeclared(declaredTotal, this.limits));
                    return;
                }
                resolve(files);
            });
            this.zipFile.on('error', reject);
            this.zipFile.readEntry();
        });
    }

    /** An entry refused from the table of contents: no document row is made for it. */
    private reject(name: string, refusal: ZipEntryRejected, jobDetail?: jobDetail): void {
        const failure: ZipEntryFailure = { path: name, code: refusal.code, message: refusal.message };
        this.rejected.push(failure);
        this.failures.push(failure);
        this.failedTasks++;
        this.logRefusal(name, refusal.message, jobDetail);
    }

    private logRefusal(name: string, message: string, jobDetail?: jobDetail): void {
        try {
            const where = jobDetail ? `upload/${jobDetail.nUPid}/${jobDetail.identifier}` : 'upload';
            this.logService.error(`ZIP entry ${name}: ${message}`, where);
        } catch (error) {
        }
    }

    async formateData(res: any[]): Promise<any[]> {
        let idCounter = 1;
        let result: any[] = [];
        const itemsMap = new Map();
        const itemIdByIds = new Map<number, string>();

        try {
            res.forEach((e) => {
                let path = e.path;
                const components = path.split('/');
                let parentId = null;
                components.forEach((component, index) => {
                    const isLastComponent = index === components.length - 1;
                    const isFolder = !isLastComponent;
                    let itemKey = `${parentId}-${component}`;

                    if (!itemsMap.has(itemKey)) {
                        itemsMap.set(itemKey, idCounter);
                        let prtId = null;
                        if (parentId) {
                            prtId = itemIdByIds.get(parentId) ?? null;
                        }
                        const id = uuidv4();
                        itemIdByIds.set(idCounter, id);
                        result.push({
                            id: id,
                            ids: idCounter,
                            isFolder: isFolder,
                            name: component,
                            parentId: prtId,
                            path: path,
                        });
                        idCounter++;
                    }
                    parentId = itemsMap.get(itemKey);
                });
            });
        } catch (error) {
            console.log('Error at reading formate file');
            // Handle error if needed
        }

        this.result = result;
        return result;
    }


    async processTask(task: any) {

        const { jobDetail, item, checkpoint } = task;
        try {
            this.logService.info(`Task processed  ${item?.path}`, `upload/${jobDetail.nUPid}/${jobDetail.identifier}`);
        } catch (error) {

        }
        try {
            if (this.stopped) return; // the ZIP passed a limit: entries not started stay as they are
            // Upload records on: a ZIP whose unpacking was cancelled stops here, like one over a limit.
            if (this.records?.enabled && await this.zipRecords(jobDetail).isCancelled(this.cancelCheckEveryMs)) {
                this.stopped ??= unpackCancelledStop();
                return;
            }
            if (!await this.performTask(jobDetail, item, checkpoint)) {
                throw new Error('ZIP entry could not be stored');
            }
            this.completedTasks++
        } catch (error) {
            if (isZipStopped(error)) {
                this.stopped ??= error;
                return;
            }
            if (isZipEntryRejected(error)) {
                await this.entryFailed(jobDetail, item, error, checkpoint);
                return;
            }
            this.logService.error(`Task process failed  ${error}`, `upload/${jobDetail.nUPid}/${jobDetail.identifier}`);
            this.failedTasks++
            await this.responseFile(jobDetail, 'F', item, error);
            throw error;

        } finally {
            this.logService.info(`Task complete  `, `upload/${jobDetail.nUPid}/${jobDetail.identifier}`);
            this.pendingTasks--;
        }
    }

    /**
     * One entry can never be unpacked (damaged, password, bomb ratio): it is reported and kept failed
     * in the checkpoint so a retry of the job does not try it again; the other entries carry on.
     */
    private async entryFailed(jobDetail: jobDetail, item: any, error: ZipEntryRejected, checkpoint?: (item?: any) => Promise<void>): Promise<void> {
        this.failedTasks++;
        item._zipFailed = { code: error.code, message: error.message };
        this.failures.push({ path: item.path, code: error.code, message: error.message });
        this.logRefusal(item.path, error.message, jobDetail);
        await this.responseFile(jobDetail, 'F', item, error);
        if (checkpoint) await checkpoint(item);
    }

    private generateTasks(jobDetail, result, checkpoint?): any[] {
        const tasks = [];
        result.forEach((item) => {
            // A 'skipped' row (same name already there, upload setting Skip) has no document: nothing to unpack.
            if (!item._zipComplete && !item._zipFailed && item.cDuplicate !== 'skipped') tasks.push({ jobDetail, item, checkpoint });
        });
        return tasks;
    }

    async extrationIndividual(jobDetail, result, checkpoint?: (item?: any) => Promise<void>): Promise<any> {

        this.logService.info(`Extration start `, `upload/${jobDetail.nUPid}/${jobDetail.identifier}`)
        const completed = result.filter(item => item._zipComplete);
        const failedBefore = result.filter(item => item._zipFailed);
        const skipped = result.filter(item => item.cDuplicate === 'skipped');
        this.entries = result;
        this.skipped = skipped.map(item => ({ path: item.path }));
        // A skipped file is done (on purpose, not failed): the progress reaches the total.
        this.completedTasks = completed.length + skipped.length;
        this.failures = [...this.rejected, ...failedBefore.map(item => ({ path: item.path, ...item._zipFailed }))];
        this.failedTasks = this.failures.length;
        this.stopped = null;
        // Bytes saved by an earlier try count towards the total (a saved entry passed its size check,
        // so its stated size is what was written).
        this.budget = { used: 0, max: this.limits.maxTotalBytes };
        for (const item of completed) {
            const entry = await this.findEntry(item.path);
            this.budget.used += Number(entry?.uncompressedSize) || 0;
        }
        this.movedFiles = result.filter(item => item._zipComplete);
        const tasks = this.generateTasks(jobDetail, result, checkpoint);

        this.logService.info(`Task Generated  ${tasks?.length}`, `upload/${jobDetail.nUPid}/${jobDetail.identifier}`)

        if (!result.length) return false;
        this.totalTasks = result.length + this.rejected.length;
        if (!tasks.length) return true;
        this.pendingTasks = tasks.length;
        this.startQueueReporting(jobDetail);
        try {
            // Wait for running entries before closing the archive or retrying the Bull job.
            const outcomes = await Promise.allSettled(tasks.map(task => this.queue.pushAsync(task)));
            // Over a limit: unpacking stops for good (no retry); entries already saved stay.
            if (this.stopped) throw this.stopped;
            const failed = outcomes.find(outcome => outcome.status === 'rejected') as PromiseRejectedResult;
            if (failed) throw failed.reason;
            this.logService.info(`All Queue Complete `, `upload/${jobDetail.nUPid}/${jobDetail.identifier}`);
            return true;
        } finally {
            this.clearLogAction();
        }
    }

    clearLogAction(): void {
        clearInterval(this.intervalOfqueue);
    }

    startQueueReporting(jobDetail: jobDetail): void {
        this.clearLogAction();
        this.intervalOfqueue = setInterval(() => {
            this.sendReport(jobDetail);
            // console.log('Total tasks:', this.totalTasks);
            // console.log('Completed tasks:', this.completedTasks);
            // console.log('Failed tasks:', this.failedTasks);
            // console.log('Pending tasks:', this.pendingTasks);
        }, 5000);
    }


    /** Files saved as a new document beside a same-named one (not failed). */
    keptCount(): number {
        return this.entries.filter(item => item?.cDuplicate === 'kept' && !item._zipFailed && item.cStatus !== 'F').length;
    }

    progress() {
        return { total: this.totalTasks, completed: this.completedTasks, failed: this.failedTasks, pending: this.pendingTasks };
    }

    /** Progress for the upload page; the final report also lists the entries not unpacked and why (first 100). */
    sendReport(jobDetail: jobDetail, final = false) {
        try {
            this.onReport?.({ total: this.totalTasks, done: this.completedTasks, failed: this.failedTasks });
        } catch (error) {
        }
        try {
            this.logService.info(`ZIP-REPORT : identifier: ${jobDetail.identifier}, ${jobDetail.nJobid}, nMasterid: ${jobDetail.nUserid}   otalTasks: ${this.totalTasks}, completedTasks: ${this.completedTasks}, failedTasks: ${this.failedTasks}, pendingTasks: ${this.pendingTasks}`, `upload/${jobDetail.nUPid}/${jobDetail.identifier}`)
        } catch (error) {
        }
        const failures = final ? { failures: this.failures.slice(0, 100), skipped: this.skipped.slice(0, 100) } : {};
        // ZIP duplicates (2026-12-17e): skippedTasks are in completedTasks; keptTasks = saved beside a same-named document.
        this.utility.emit({ event: 'ZIP-REPORT', data: { identifier: jobDetail.identifier, nJobid: jobDetail.nJobid, nMasterid: jobDetail.nUserid, totalTasks: this.totalTasks, completedTasks: this.completedTasks, failedTasks: this.failedTasks, pendingTasks: this.pendingTasks, skippedTasks: this.skipped.length, keptTasks: this.keptCount(), ...failures } });

    }

    async failedTask(nJobid: string, jobDetail: jobDetail): Promise<any> {
        // update failed tasks to db
        console.log('Failed task ', nJobid);

        try {
            this.logService.info(`Failed task :  ${nJobid}`, `upload/${jobDetail.nUPid}/${jobDetail.identifier}`)
        } catch (error) {
            console.log(error);
        }
        try {
            this.zipFile.close();
        } catch (error) {
            console.log('Failed to close zip file', error);
        }
        await this.fileInfo.jobFailed(nJobid);
        return true;
    }


    private async performTask(jobDetail, item, checkpoint?: (item?: any) => Promise<void>): Promise<boolean> {
        const entry = await this.findEntry(item.path);
        const extractionPath = item._zipExtractionPath || item.cSavepath;
        // Keep the ZIP entry's native path separate from a checkpointed conversion path.
        const Fpath = resolveUploadDocPath(this.config.get('ASSETS'), extractionPath);
        if (!Fpath) {
            if (extractionPath) {
                this.logService.error(`Refused unsafe extraction path`, `upload/${jobDetail.nUPid}/${jobDetail.identifier}`);
                await this.responseFile(jobDetail, 'F', item);
            }
            return false;
        }
        if (!entry) return false;
        if (!await this.movefiles(entry, jobDetail, Fpath)) {
            await this.responseFile(jobDetail, 'F', item);
            return false;
        }
        item._zipExtractionPath = extractionPath;
        const written = this.entryHashes.get(Fpath);
        if (written) {
            item._zipHash = written;
            this.entryHashes.delete(Fpath);
        }
        if (isNestedZip(item.path)) return this.storeNestedZip(jobDetail, item, Fpath, checkpoint);
        // A converted source is retained on a failed copy. If a process stopped after cleanup,
        // regenerate that source while retaining its checkpointed resource ID.
        const convertedPath = resolveUploadDocPath(this.config.get('ASSETS'), item.cSavepath);
        if (!convertedPath) {
            await this.responseFile(jobDetail, 'F', item);
            return false;
        }
        if (item.cSavepath !== extractionPath && !fs.existsSync(convertedPath)) {
            item.cSavepath = extractionPath;
        }
        const storedSourcePath = item.cSavepath === extractionPath ? Fpath : convertedPath;
        const nativePath = jobDetail.converttype === 'B' || jobDetail.converttype === 'C' ? extractionPath : null;
        if (jobDetail.converttype !== 'B' || !item._zipNativeCopied) {
            if (!await this.movetos3.MovingToS3(jobDetail, jobDetail.converttype, item, storedSourcePath, nativePath, false, checkpoint)) {
                throw new Error('ZIP entry storage or notification admission failed');
            }
            if (jobDetail.converttype === 'B') {
                item._zipNativeCopied = true;
                if (checkpoint) await checkpoint(item);
            }
        }
        if (jobDetail.converttype === 'B') {
            if (!await this.movetos3.MovingToS3(jobDetail, 'C', item, storedSourcePath, nativePath, true, checkpoint)) {
                throw new Error('ZIP converted entry storage or notification admission failed');
            }
        }
        if (this.records?.enabled) this.zipRecords(jobDetail).entrySaved(item, extractionPath, jobDetail.converttype);
        await this.responseFile(jobDetail, jobDetail?.verificationResult?.isValidate ? 'C' : 'V', item);
        item._zipComplete = true;
        if (checkpoint) await checkpoint(item);
        return true;
    }


    /**
     * A ZIP inside the ZIP is kept as a document as it is: never unpacked, not sent to conversion
     * (it cannot become a PDF) nor to OCR, whatever the upload's settings.
     */
    private async storeNestedZip(jobDetail: jobDetail, item: any, Fpath: string, checkpoint?: (item?: any) => Promise<void>): Promise<boolean> {
        const asStored: jobDetail = { ...jobDetail, bIsocr: false };
        if (!await this.movetos3.MovingToS3(asStored, 'N', item, Fpath, null, false, checkpoint)) {
            throw new Error('ZIP entry storage or notification admission failed');
        }
        if (this.records?.enabled) this.zipRecords(jobDetail).entrySaved(item, item._zipExtractionPath, 'N');
        await this.responseFile(jobDetail, asStored?.verificationResult?.isValidate ? 'C' : 'V', item);
        item._zipComplete = true;
        if (checkpoint) await checkpoint(item);
        return true;
    }


    async wait(tm): Promise<boolean> {
        return new Promise((resolve, reject) => {
            setTimeout(() => {
                resolve(true);
            }, tm);
        });
    }


    /**
     * Unpacks one entry to `outputDirectory`. Every chunk is checked before it reaches the disk
     * (EntryLimiter): size against the table of contents, ratio against the packed bytes zlib really
     * read, the ZIP's total. An entry that can never be unpacked rejects with ZipEntryRejected, a ZIP
     * over its total with ZipStopped; nothing of either is left on disk. False, as before, when the
     * disk side failed (the job's retry tries again).
     */
    async movefiles(entry: any, jobDetail: jobDetail, outputDirectory: string): Promise<boolean> {
        const where = `upload/${jobDetail.nUPid}/${jobDetail.identifier}`;
        let source: Readable;
        try {
            source = await this.openEntryStream(entry);
        } catch (err) {
            try {
                this.logService.error(`(openReadStream) FAILED TO MOVE ${outputDirectory} :  ${err?.message ?? JSON.stringify(err)}`, where)
            } catch (error) {
                console.log(error);
            }
            console.log('FAILED TO MOVE', err);
            const message = String(err?.message ?? '');
            if (err?.syscall || /^closed$/i.test(message)) return false; // the archive could not be read now: retry
            if (/encrypted/i.test(message)) throw entryFailures.encrypted();
            if (/compression method/i.test(message)) throw entryFailures.unsupported(entry?.compressionMethod);
            throw entryFailures.corrupted('its data cannot be found');
        }

        const limiter = new EntryLimiter(entry, this.limits, this.budget);
        const stages: any[] = entry.compressionMethod === 8 ? [limiter.inflater(), limiter.check()] : [limiter.check()];
        // Upload records on: the entry is hashed while it is written (its stored-file record), never read again.
        const hash = this.records?.enabled ? new EntryHash() : null;
        if (hash) stages.push(hash.stream);
        const writeStream = fs.createWriteStream(outputDirectory);
        // yauzl's read stream is piped in, as yauzl itself does: its destroy() never emits 'close',
        // so stream.pipeline would wait on it for ever once an entry is stopped part-way.
        source.on('error', (err) => stages[0].destroy(err));
        source.pipe(stages[0]);
        try {
            await (pipeline as (...streams: any[]) => Promise<void>)(...stages, writeStream);
            if (hash) this.entryHashes.set(outputDirectory, hash.result());
            return true;
        } catch (err) {
            source.unpipe(stages[0]);
            try { (source as any).destroy(); } catch (error) { }
            limiter.release();
            await this.removePartial(outputDirectory, writeStream);
            try {
                this.logService.error(`FAILED TO MOVE ${outputDirectory} :  ${err?.message ?? JSON.stringify(err)}`, where)
            } catch (error) {
                console.log(error);
            }
            console.log('FAILED TO MOVE', err);
            if (isZipStopped(err) || isZipEntryRejected(err)) throw err;
            // Reading the archive or writing the disk failed (or the stream was cut): retry later.
            if (err?.syscall || err?.code === 'ERR_STREAM_PREMATURE_CLOSE') return false;
            throw entryFailures.corrupted('its data cannot be read'); // zlib could not inflate it
        }
    }

    /** The entry's packed bytes (deflated entries are inflated by EntryLimiter, which counts them). */
    private openEntryStream(entry: any): Promise<Readable> {
        return new Promise((resolve, reject) => {
            try {
                const options = entry.compressionMethod === 8 ? { decompress: false } : null;
                this.zipFile.openReadStream(entry, options, (err: Error, readStream: Readable) => err ? reject(err) : resolve(readStream));
            } catch (err) {
                reject(err);
            }
        });
    }

    /** Removes what was written of an entry that is not kept (the entry's own new file). */
    private async removePartial(outputDirectory: string, writeStream: fs.WriteStream): Promise<void> {
        try {
            if (!writeStream.closed) await new Promise(resolve => { writeStream.once('close', resolve); writeStream.destroy(); });
        } catch (error) {
        }
        try {
            await fs.promises.unlink(outputDirectory);
        } catch (error) {
        }
    }

    /** Upload records of this ZIP (inactive when the records are off or the ZIP has no batch). */
    zipRecords(jobDetail: jobDetail): ZipRecords {
        this.zipRecordsOf ??= new ZipRecords(this.records, jobDetail);
        return this.zipRecordsOf;
    }

    /** Upload records: the ZIP is done or stopped; its outcome and what is left are written (in the background). */
    recordOutcome(jobDetail: jobDetail, stop?: ZipStopped | null): void {
        if (!this.records?.enabled) return;
        try {
            this.zipRecords(jobDetail).finish(this, stop);
        } catch (error) {
            this.records.warn(`ZIP ${jobDetail?.nJobid}: outcome not recorded: ${error?.message ?? error}`);
        }
    }

    /** Upload records: writes what this ZIP's records hold so far (a job that fails keeps the records of what it saved). */
    recordFlush(jobDetail: jobDetail): void {
        if (!this.records?.enabled) return;
        try {
            this.zipRecords(jobDetail).flush();
        } catch (error) {
            this.records.warn(`ZIP ${jobDetail?.nJobid}: records not written: ${error?.message ?? error}`);
        }
    }

    async findEntry(path: any): Promise<any> {
        if (this.entryIndexOf !== this.files || !this.entryIndex) {
            this.entryIndex = new Map();
            for (const file of this.files ?? []) {
                const key = String(file.path).toLowerCase();
                if (!this.entryIndex.has(key)) this.entryIndex.set(key, file.entry); // first match, as before
            }
            this.entryIndexOf = this.files;
        }
        return this.entryIndex.get(String(path).toLowerCase()) || false;
    }


    async responseFile(jobDetail: jobDetail, status: string, item: any, error?: any) {
        console.log(`File move ${status == 'C' ? 'completed' : 'failed'}`, error);
        this.movedFiles.push(Object.assign(item, { cStatus: status }));

        try {
            this.logService.info(`File move ${status == 'C' ? 'completed' : 'failed'} ${this.completedTasks}/${this.totalTasks} , ${error}`, `upload/${jobDetail.nUPid}/${jobDetail.identifier}`)
        } catch (error) {

        }
        if (this.movedFiles?.length >= this.zipUpdateBatch) {
            const movedFiles = [...this.movedFiles];
            this.movedFiles = [];
            await this.saveFinal(jobDetail.nJobid, jobDetail, false, movedFiles);
        }

    }


    async saveFinal(nJobid: string, jobDetail: jobDetail, bIsFinal: boolean, movedFiles?: any[]) {

        // let list = this.movedFiles.map(({ nBundledetailid, cStatus, isValidate, totalpages, totalsizeoffile, pagerotation }) => ({ nBundledetailid, cStatus, isValidate, totalpages, totalsizeoffile, pagerotation }))
        try {

            // A failed entry is not sent: et_upload_unzip_update_bundledetail would mark it complete.
            const files = (movedFiles || this.movedFiles).filter((e) => e?.cStatus !== 'F');
            if (!bIsFinal && !files.length) return { msg: 1 };

            let listdata = files.map((e) => {
                return {
                    nBundledetailid: e.nBundledetailid,
                };
            });


            let list = files.map((e) => {
                return {
                    nBundledetailid: e.nBundledetailid,
                    status: e.status,
                    isValidate: e.isValidate,
                    totalpages: e.totalpages,
                    totalsizeoffile: e.totalsizeoffile,
                    pagerotation: e.pagerotation ? e.pagerotation : "0"
                };
            });

            const result = await this.fileInfo.finalUpdate({
                nJobid: nJobid,
                jFiles: JSON.stringify(list),
                cIsFinal: bIsFinal ? 'Y' : 'N'
            });
            if (result?.msg === -1) throw new Error('ZIP final status could not be saved');
            return result;
            // } else {
            // return await this.failedTask(nJobid, jobDetail);
            // }
        } catch (error) {

            throw error;
        }


    }



}
