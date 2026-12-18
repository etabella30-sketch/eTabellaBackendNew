jest.mock('child_process', () => ({ exec: jest.fn() }));
jest.mock('fs/promises', () => ({ unlink: jest.fn(async () => undefined) }));
import 'reflect-metadata';
import { exec } from 'child_process';
import { Logger } from '@nestjs/common';
import { Test } from '@nestjs/testing';
import { ConfigService } from '@nestjs/config';
import { getQueueToken } from '@nestjs/bull';
import { BULL_MODULE_ON_QUEUE_EVENT, BULL_MODULE_QUEUE, BULL_MODULE_QUEUE_PROCESS } from '@nestjs/bull/dist/bull.constants';
import { DbService } from '@app/global/db/pg/db.service';
import { LogService } from '@app/global/utility/log/log.service';
import { UploadService } from '../upload.service';
import { FileVersionService } from '../services/file-version/file-version.service';
import { QueueManageService } from '../services/queue-manage/queue-manage.service';
import { UtilityService } from '../services/utility/utility.service';
import { filecopyService } from '../services/filecopy/filecopy.service';
import {
    DOCUMENT_NOTIFICATION_CONCURRENCY, DOCUMENT_NOTIFICATION_JOB, DOCUMENT_NOTIFICATION_JOB_OPTIONS, DOCUMENT_NOTIFICATION_QUEUE,
    DOCUMENT_NOTIFICATION_QUEUE_OPTIONS,
} from '../services/filecopy/document-notification.queue';
import { DocumentNotificationProcessor } from './document-notification.processor';
import { FileCopyProcessor } from './copy-file.processor';

// D4 (owner 2026-12-18): "file uploaded" notifications run on their own Bull queue. On 'filecopy-process' 5,000
// failing notification retries took the copy queue's slots and a 600 MB copy waited minutes behind them.

const DOCUMENT = '11111111-1111-4111-8111-111111111111';
const UPLOAD = '22222222-2222-4222-8222-222222222222';
const ACTOR = '33333333-3333-4333-8333-333333333333';
const CASE = '55555555-5555-4555-8555-555555555555';
const PATH = 'doc/case1/final.pdf';
const config = { get: (key: string) => ({ S3_SYNC_PATH: '/fixtures/', S3_BUCKET_PATH: 's3://fixtures/', S3_EXC_PATH: 's3cmd' }[key]) };

beforeEach(() => {
    jest.clearAllMocks();
    (exec as unknown as jest.Mock).mockImplementation((_cmd, callback) => callback(null, 'ok', ''));
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    jest.spyOn(console, 'error').mockImplementation(() => undefined);
});
afterEach(() => jest.restoreAllMocks());

/** The real filecopyService built by Nest, with both queues present as they are in UploadModule. */
async function wired() {
    const notificationQueue = { add: jest.fn().mockResolvedValue({ id: 'notification-job' }) };
    const copyQueue = { add: jest.fn().mockResolvedValue({ id: 'copy-job' }) };
    const db = { rowQuery: jest.fn().mockResolvedValue({ success: true, data: [{ nBundledetailid: DOCUMENT, nCaseid: CASE, actor: ACTOR }] }) };
    const utility = { emit: jest.fn() };
    const moduleRef = await Test.createTestingModule({
        providers: [
            filecopyService,
            { provide: UploadService, useValue: {} },
            { provide: ConfigService, useValue: config },
            { provide: LogService, useValue: { info: jest.fn(), error: jest.fn() } },
            { provide: DbService, useValue: db },
            { provide: FileVersionService, useValue: {} },
            { provide: QueueManageService, useValue: {} },
            { provide: UtilityService, useValue: utility },
            { provide: getQueueToken('document-notification'), useValue: notificationQueue },
            { provide: getQueueToken('filecopy-process'), useValue: copyQueue },
        ],
    }).compile();
    const service = moduleRef.get(filecopyService);
    jest.spyOn(service, 'removeUpdateVersion').mockResolvedValue(undefined);
    return { service, notificationQueue, copyQueue, db, utility };
}

describe('document-notification queue settings', () => {
    it('is a queue of its own, not the file-copy queue', () => {
        expect(DOCUMENT_NOTIFICATION_QUEUE).toBe('document-notification');
        expect(DOCUMENT_NOTIFICATION_JOB).toBe('document-notification');
        expect(DOCUMENT_NOTIFICATION_QUEUE_OPTIONS).toEqual({
            name: 'document-notification',
            defaultJobOptions: DOCUMENT_NOTIFICATION_JOB_OPTIONS,
            limiter: { max: 1000, duration: 60_000 },
        });
    });

    it('retries 8 times with exponential backoff from 2 s, gives up on a hung attempt after 2 min, keeps failures', () => {
        expect(DOCUMENT_NOTIFICATION_JOB_OPTIONS).toEqual({
            attempts: 8, backoff: { type: 'exponential', delay: 2000 }, timeout: 120_000, removeOnComplete: true, removeOnFail: false,
        });
        expect(Object.isFrozen(DOCUMENT_NOTIFICATION_JOB_OPTIONS)).toBe(true);
        expect(Object.isFrozen(DOCUMENT_NOTIFICATION_QUEUE_OPTIONS)).toBe(true);
        expect(DOCUMENT_NOTIFICATION_CONCURRENCY).toBe(2);
    });
});

describe('FilecopyService queues notifications on the document-notification queue only', () => {
    it('a stored file adds its notification to document-notification and nothing to filecopy-process', async () => {
        const f = await wired();
        await expect(f.service.copyFile(PATH, 'C', null, DOCUMENT, null, null, null, UPLOAD)).resolves.toBe(true);
        expect(f.notificationQueue.add).toHaveBeenCalledTimes(1);
        expect(f.notificationQueue.add).toHaveBeenCalledWith('document-notification', { documentId: DOCUMENT, uploadId: UPLOAD, path: PATH },
            { jobId: expect.stringMatching(/^document-notification-[0-9a-f]{64}$/), ...DOCUMENT_NOTIFICATION_JOB_OPTIONS });
        expect(f.copyQueue.add).not.toHaveBeenCalled();
        // The copy only queues the work; the lookup and the sending happen in the notification worker.
        expect(f.db.rowQuery).not.toHaveBeenCalled();
        expect(f.utility.emit).not.toHaveBeenCalled();
    });

    it('keeps the jobId dedupe: the same document, upload and path give the same job', async () => {
        const f = await wired();
        await f.service.copyFile(PATH, 'C', null, DOCUMENT, null, null, null, UPLOAD);
        await f.service.copyFile(PATH, 'C', null, DOCUMENT, null, null, null, UPLOAD);
        const [first, second] = f.notificationQueue.add.mock.calls.map((call) => call[2].jobId);
        expect(second).toBe(first);
        await f.service.copyFile('doc/case1/other.pdf', 'C', null, DOCUMENT, null, null, null, UPLOAD);
        expect(f.notificationQueue.add.mock.calls[2][2].jobId).not.toBe(first);
    });
});

describe('DocumentNotificationProcessor', () => {
    const fileService = () => ({ publishDocumentUploaded: jest.fn().mockResolvedValue(undefined), copyFile: jest.fn() });

    it('is the worker of the document-notification queue, with its own concurrency, and logs failures', () => {
        expect(Reflect.getMetadata(BULL_MODULE_QUEUE, DocumentNotificationProcessor)).toEqual({ name: 'document-notification' });
        expect(Reflect.getMetadata(BULL_MODULE_QUEUE_PROCESS, DocumentNotificationProcessor.prototype.handle))
            .toEqual({ name: 'document-notification', concurrency: 2 });
        expect(Reflect.getMetadata(BULL_MODULE_ON_QUEUE_EVENT, DocumentNotificationProcessor.prototype.onFailed)).toMatchObject({ eventName: 'failed' });
    });

    it('sends the notification from the job\'s document, upload and path only (other job fields are ignored)', async () => {
        const service = fileService();
        const data = { documentId: DOCUMENT, uploadId: UPLOAD, path: PATH, actor: 'forged-actor', nCaseid: 'forged-case', nMasterid: 'forged' };
        await expect(new DocumentNotificationProcessor(service as any).handle({ data } as any)).resolves.toBeUndefined();
        expect(service.publishDocumentUploaded).toHaveBeenCalledWith(DOCUMENT, UPLOAD, PATH);
        expect(service.publishDocumentUploaded.mock.calls[0]).toHaveLength(3);
        expect(service.copyFile).not.toHaveBeenCalled();
    });

    it('rejects when sending fails, so Bull retries the job on its own queue', async () => {
        const service = fileService();
        service.publishDocumentUploaded.mockRejectedValue(new Error('Stored upload metadata is unavailable'));
        await expect(new DocumentNotificationProcessor(service as any).handle({ data: { documentId: DOCUMENT, uploadId: UPLOAD, path: PATH } } as any))
            .rejects.toThrow('Stored upload metadata is unavailable');
    });

    it('logs a failed attempt that will be retried as a warning, with the job and document, never the file path', () => {
        const warn = jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
        const error = jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);
        const job = { id: 'document-notification-abc', attemptsMade: 1, opts: { attempts: 8 }, data: { documentId: DOCUMENT, uploadId: UPLOAD, path: PATH } };
        new DocumentNotificationProcessor(fileService() as any).onFailed(job as any, new Error('function nt_file_visible does not exist'));
        expect(error).not.toHaveBeenCalled();
        const message = String(warn.mock.calls[0][0]);
        expect(message).toContain('document-notification-abc');
        expect(message).toContain(DOCUMENT);
        expect(message).toContain('1/8');
        expect(message).toContain('function nt_file_visible does not exist');
        expect(message).not.toContain(PATH);
        expect(message).not.toContain('final.pdf');
    });

    it('logs the last failed attempt as an error, without credentials or line breaks from the error text', () => {
        const warn = jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
        const error = jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);
        const job = { id: 'document-notification-abc', attemptsMade: 8, opts: { attempts: 8 }, data: { documentId: 'not-a-uuid', path: PATH } };
        new DocumentNotificationProcessor(fileService() as any)
            .onFailed(job as any, new Error(`broker down: redis://app:s3cret-pass@10.0.0.9:6379\nstack line ${'x'.repeat(600)}`));
        expect(warn).not.toHaveBeenCalled();
        const message = String(error.mock.calls[0][0]);
        expect(message).toContain('8/8');
        expect(message).not.toContain('s3cret-pass');
        expect(message).not.toContain('not-a-uuid');
        expect(message).not.toContain('\n');
        expect(message.length).toBeLessThan(500);
    });
});

describe('drain: notification jobs already waiting in filecopy-process at deploy time', () => {
    it('filecopy-process keeps a handler for the old job name, with the same 2 slots as before', () => {
        expect(Reflect.getMetadata(BULL_MODULE_QUEUE, FileCopyProcessor)).toEqual({ name: 'filecopy-process' });
        expect(Reflect.getMetadata(BULL_MODULE_QUEUE_PROCESS, FileCopyProcessor.prototype.handleDocumentNotification))
            .toEqual({ name: 'document-notification', concurrency: 2 });
        expect(Reflect.getMetadata(BULL_MODULE_QUEUE_PROCESS, FileCopyProcessor.prototype.handleCopyFile)).toEqual({ concurrency: 2 });
    });

    it('an old job runs the same code as the new worker', async () => {
        const service = { publishDocumentUploaded: jest.fn().mockResolvedValue(undefined) };
        const data = { documentId: DOCUMENT, uploadId: UPLOAD, path: PATH, actor: 'forged-actor' };
        await new FileCopyProcessor(service as any, { add: jest.fn() } as any).handleDocumentNotification({ data } as any);
        await new DocumentNotificationProcessor(service as any).handle({ data } as any);
        expect(service.publishDocumentUploaded).toHaveBeenCalledTimes(2);
        expect(service.publishDocumentUploaded.mock.calls[0]).toEqual(service.publishDocumentUploaded.mock.calls[1]);
        expect(service.publishDocumentUploaded.mock.calls[0]).toEqual([DOCUMENT, UPLOAD, PATH]);
    });
});

describe('a failing notification never holds up a file copy', () => {
    it('while notifications fail (missing DB function), copies still finish and add nothing to filecopy-process', async () => {
        const f = await wired();
        f.db.rowQuery.mockRejectedValue(new Error('function nt_file_visible(uuid) does not exist'));
        const copies = new FileCopyProcessor(f.service, { add: jest.fn() } as any);
        const notifications = new DocumentNotificationProcessor(f.service);

        await copies.handleCopyFile({ data: { cPath: PATH, converttype: 'C', nBundledetailid: DOCUMENT, nUPid: UPLOAD } } as any);
        const queued = f.notificationQueue.add.mock.calls[0];
        await expect(notifications.handle({ data: queued[1] } as any)).rejects.toThrow('does not exist');

        await expect(copies.handleCopyFile({ data: { cPath: 'doc/case1/big.pdf', converttype: 'C', nBundledetailid: DOCUMENT, nUPid: UPLOAD } } as any))
            .resolves.toBeUndefined();
        expect((exec as unknown as jest.Mock).mock.calls.map((call) => call[0])).toEqual([
            's3cmd put /fixtures/doc/case1/final.pdf s3://fixtures/doc/case1/final.pdf',
            's3cmd put /fixtures/doc/case1/big.pdf s3://fixtures/doc/case1/big.pdf',
        ]);
        expect(f.notificationQueue.add).toHaveBeenCalledTimes(2);
        expect(f.copyQueue.add).not.toHaveBeenCalled();
    });

    it('a copy does not wait for a notification that hangs', async () => {
        const f = await wired();
        f.db.rowQuery.mockReturnValue(new Promise(() => undefined));
        const copies = new FileCopyProcessor(f.service, { add: jest.fn() } as any);
        let settled = false;
        new DocumentNotificationProcessor(f.service).handle({ data: { documentId: DOCUMENT, uploadId: UPLOAD, path: PATH } } as any)
            .then(() => { settled = true; }, () => { settled = true; });
        await expect(copies.handleCopyFile({ data: { cPath: PATH, converttype: 'C', nBundledetailid: DOCUMENT, nUPid: UPLOAD } } as any))
            .resolves.toBeUndefined();
        expect(settled).toBe(false);
        expect(f.db.rowQuery).toHaveBeenCalledTimes(1);
        expect(f.notificationQueue.add).toHaveBeenCalledTimes(1);
    });
});
