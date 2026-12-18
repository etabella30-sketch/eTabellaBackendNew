import type { Job } from 'bull';
import { notificationUuid } from '@app/global/utility/notifications/notification-message';

/**
 * D4 (owner 2026-12-18): the "file uploaded" document notifications have their own Bull queue and worker
 * (DocumentNotificationProcessor). They used to be jobs named 'document-notification' on 'filecopy-process'; Bull lets
 * every worker of a queue take the next job whatever its name, so when the notification step failed (a missing
 * database function) about 5,000 notification retries held the copy queue's slots and rate limit, and a 600 MB copy
 * waited minutes behind them. Now a notification failure can only slow other notifications.
 *
 * What a notification does is unchanged: filecopyService.publishDocumentUploaded, with the same job data and the same
 * jobId dedupe (one job per document, upload and stored path).
 */
export const DOCUMENT_NOTIFICATION_QUEUE = 'document-notification';
export const DOCUMENT_NOTIFICATION_JOB = 'document-notification';

/** Jobs this queue's worker runs at once (in this app process). */
export const DOCUMENT_NOTIFICATION_CONCURRENCY = 2;

/**
 * Tried 8 times, waiting 2, 4, 8 ... 128 s in between (about 4 min in all), as before. An attempt that hangs (the
 * database pool has no statement timeout) is failed after 2 min so it cannot hold a slot for ever; trying again sends
 * nothing twice, because the socket app stores a notification once per user and cEventKey. A finished job is removed;
 * a job that failed every attempt is kept in the queue's failed list for checking (and keeps its jobId taken).
 */
export const DOCUMENT_NOTIFICATION_JOB_OPTIONS = Object.freeze({
    attempts: 8,
    backoff: { type: 'exponential', delay: 2000 },
    timeout: 120_000,
    removeOnComplete: true,
    removeOnFail: false,
});

/** Registered in UploadModule. The rate limit is the one the app's other queues have: at most 1,000 jobs a minute. */
export const DOCUMENT_NOTIFICATION_QUEUE_OPTIONS = Object.freeze({
    name: DOCUMENT_NOTIFICATION_QUEUE,
    defaultJobOptions: DOCUMENT_NOTIFICATION_JOB_OPTIONS,
    limiter: { max: 1000, duration: 60_000 },
});

export interface DocumentNotificationSender {
    publishDocumentUploaded(documentId: string | undefined, uploadId: string | undefined, path: string): Promise<void>;
}

/**
 * Runs one notification job: the job's document, upload and stored path only; anything else in the job is ignored
 * (the recipients and the sender are looked up again). Rejects when sending failed, so Bull tries again.
 */
export async function runDocumentNotification(sender: DocumentNotificationSender, data: any): Promise<void> {
    const { documentId, uploadId, path } = data ?? {};
    await sender.publishDocumentUploaded(documentId, uploadId, path);
}

const MAX_REASON = 300;

/**
 * The log line for a failed attempt: job id, document id (only when it is a UUID), attempt count and the error text.
 * The stored path (it carries the file name) and the rest of the job are left out; credentials in a URL
 * (scheme://user:password@host) are masked and the text is kept to one line of at most 300 characters.
 */
export function documentNotificationFailure(job: Pick<Job, 'id' | 'attemptsMade' | 'opts' | 'data'>, error: unknown): { final: boolean; message: string } {
    const attempts = Number(job?.opts?.attempts) || 1;
    const made = Number(job?.attemptsMade) || 0;
    const final = made >= attempts;
    const document = notificationUuid(job?.data?.documentId) ?? 'unknown';
    const text = error instanceof Error ? error.message : String(error);
    const reason = text.replace(/([a-z][a-z0-9+.-]*:\/\/)[^\s/@]+@/gi, '$1***@').replace(/\s+/g, ' ').trim().slice(0, MAX_REASON);
    const message = final
        ? `Document notification ${job?.id} for document ${document} failed on its last attempt (${made}/${attempts}); not tried again: ${reason}`
        : `Document notification ${job?.id} for document ${document} failed on attempt ${made}/${attempts}; will try again: ${reason}`;
    return { final, message };
}
