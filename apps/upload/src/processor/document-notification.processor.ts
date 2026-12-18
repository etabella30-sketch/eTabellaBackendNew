import { Logger } from '@nestjs/common';
import { OnQueueFailed, Process, Processor } from '@nestjs/bull';
import { Job } from 'bull';
import { filecopyService } from '../services/filecopy/filecopy.service';
import {
    DOCUMENT_NOTIFICATION_CONCURRENCY, DOCUMENT_NOTIFICATION_JOB, DOCUMENT_NOTIFICATION_QUEUE, documentNotificationFailure,
    runDocumentNotification,
} from '../services/filecopy/document-notification.queue';

/**
 * The worker of the 'document-notification' queue (D4, owner 2026-12-18): sends "File uploaded" for a document whose
 * final file is stored. It runs apart from the file copies ('filecopy-process'), with its own concurrency, retries and
 * failure log, so a notification that keeps failing cannot hold up a copy. Settings: document-notification.queue.ts.
 */
@Processor(DOCUMENT_NOTIFICATION_QUEUE)
export class DocumentNotificationProcessor {
    private readonly logger = new Logger('document-notification');

    constructor(private readonly fileService: filecopyService) { }

    @Process({ name: DOCUMENT_NOTIFICATION_JOB, concurrency: DOCUMENT_NOTIFICATION_CONCURRENCY })
    async handle(job: Job): Promise<void> {
        await runDocumentNotification(this.fileService, job.data);
    }

    /** Every failed attempt: a warning while Bull will try again, an error when it was the last one. */
    @OnQueueFailed()
    onFailed(job: Job, error: unknown): void {
        const { final, message } = documentNotificationFailure(job, error);
        if (final) this.logger.error(message);
        else this.logger.warn(message);
    }
}
