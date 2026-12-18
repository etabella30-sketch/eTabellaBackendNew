import { Injectable, OnModuleInit } from '@nestjs/common';
import { UploadCleanerService } from '../upload-cleaner/upload-cleaner.service';
import { UploadRecordsService } from './upload-records.service';
import { UploadLoadFileService } from './upload-load-file.service';

/**
 * Upload records 2026-12-17: connects the records to the services that do not depend on them. Only when
 * UPLOAD_RECORDS_ENABLED is on:
 *  - the cleaner's removed uploads are marked expired (et_upload_mark_ended, source 'cleaner');
 *  - each saved document gets the details of its load file row, if its batch has one (UploadLoadFileService).
 */
@Injectable()
export class UploadRecordsWiring implements OnModuleInit {
    constructor(
        private readonly records: UploadRecordsService,
        private readonly cleaner: UploadCleanerService,
        private readonly loadFile: UploadLoadFileService,
    ) { }

    onModuleInit(): void {
        if (!this.records.enabled) return;
        this.cleaner.onExpired((identifiers) => this.records.markExpired(identifiers));
        this.records.onSaved((saved) => this.loadFile.applySaved(saved));
    }
}
