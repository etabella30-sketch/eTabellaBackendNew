import 'reflect-metadata';
import { getQueueOptionsToken, getQueueToken } from '@nestjs/bull';
import { UploadModule } from './upload.module';
import { FileCopyProcessor } from './processor/copy-file.processor';
import { DocumentNotificationProcessor } from './processor/document-notification.processor';
import { DOCUMENT_NOTIFICATION_QUEUE_OPTIONS } from './services/filecopy/document-notification.queue';

// D4 (owner 2026-12-18): the "file uploaded" notifications have their own queue and worker in the upload app.
// The options are read from what UploadModule registers; no queue is built, so no Redis is needed.

const imports = Reflect.getMetadata('imports', UploadModule) as any[];

/** The options BullModule.registerQueue gives the named queue, as Bull would receive them (no shared config). */
function registered(name: string) {
    const provider = imports.flatMap((m) => m?.providers ?? []).find((p) => p?.provide === getQueueOptionsToken(name));
    return provider?.useFactory({ getDependencyRef: () => ({}) });
}

describe('UploadModule document-notification wiring', () => {
    it('registers the document-notification queue with its own settings and exports it for injection', () => {
        expect(registered('document-notification')).toEqual(DOCUMENT_NOTIFICATION_QUEUE_OPTIONS);
        expect(imports.flatMap((m) => m?.exports ?? []).some((p) => p?.provide === getQueueToken('document-notification'))).toBe(true);
    });

    it('leaves the filecopy-process queue as it was', () => {
        expect(registered('filecopy-process')).toEqual({
            name: 'filecopy-process', defaultJobOptions: { removeOnComplete: true, removeOnFail: true }, limiter: { max: 1000, duration: 60000 },
        });
    });

    it('runs the notification worker next to the file-copy worker', () => {
        const providers = Reflect.getMetadata('providers', UploadModule) as any[];
        expect(providers).toContain(DocumentNotificationProcessor);
        expect(providers).toContain(FileCopyProcessor);
    });
});
