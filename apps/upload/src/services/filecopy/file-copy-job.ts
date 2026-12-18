/**
 * BT-4 (big tests 2026-12-18, rechecked): options of every 'filecopy-process' job (a file copied to storage).
 * A copy is tried 3 times, 5 minutes apart. One that failed all its tries used to be deleted with its job
 * (removeOnFail: true), so nothing recorded it; it is now kept for 30 days (at most 10,000 jobs) so it can be found and
 * retried, and FileCopyProcessor.onFailed writes one error line when the last try fails.
 */
import type { Job, JobOptions } from 'bull';

export const FILE_COPY_KEEP_FAILED_DAYS = 30;
const KEEP_FAILED_JOBS = 10_000;

/** A new object each time: Bull may change the options it is given. */
export function fileCopyJobOptions(): JobOptions {
    return {
        removeOnComplete: true,
        removeOnFail: { age: FILE_COPY_KEEP_FAILED_DAYS * 24 * 3600, count: KEEP_FAILED_JOBS },
        timeout: 1000 * 60 * 60 * 1,
        attempts: 3,
        backoff: 1000 * 60 * 5,
    };
}

/** At Bull's 'failed' event the try has already been counted: the last one is when the count reaches the attempts. */
export function isFinalAttempt(job: Pick<Job, 'attemptsMade' | 'opts'>): boolean {
    return Number(job?.attemptsMade ?? 0) >= Number(job?.opts?.attempts ?? 1);
}
