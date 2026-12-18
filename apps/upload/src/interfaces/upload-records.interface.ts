import { ApiProperty } from '@nestjs/swagger';
import { ArrayMaxSize, ArrayMinSize, IsArray, IsIn, IsInt, IsOptional, IsString, IsUUID, Max, MaxLength, Min } from 'class-validator';
import { IsItUUID } from '@app/global/decorator/is-uuid-nullable.decorator';
import { Type } from 'class-transformer';

/** POST upload/cancel-remaining (upload records 2026-12-17; only when UPLOAD_RECORDS_ENABLED is on). */
export class CancelRemainingReq {
    @ApiProperty({ description: 'Case of the batch' })
    @IsItUUID()
    nCaseid: string;

    @ApiProperty({ description: 'Upload batch (UploadMaster)' })
    @IsItUUID()
    nUPid: string;

    @ApiProperty({ required: false, type: [String], description: 'Upload files to cancel (1-5000); absent = every file of the batch not yet saved' })
    @IsOptional()
    @IsArray()
    @ArrayMaxSize(5000)
    @IsString({ each: true })
    jUDids?: string[];

    @ApiProperty({ required: false, description: 'Why (kept in the audit log), at most 500 characters' })
    @IsOptional()
    @IsString()
    @MaxLength(500)
    cReason?: string;

    @ApiProperty({ required: false, enum: ['upload-page', 'processes'], description: 'Where the cancel was asked (default upload-page)' })
    @IsOptional()
    @IsIn(['upload-page', 'processes'])
    cSource?: 'upload-page' | 'processes';

    /**
     * Written by JwtMiddleware from the token on every request (body.nMasterid); listed so the global pipe
     * (forbidNonWhitelisted) accepts it. Never trusted: the route acts as req.uploadCaller (@AuthCaller).
     */
    @ApiProperty({ required: false, description: 'Set by the server from the sign-in token; ignored if sent' })
    @IsOptional()
    @IsString()
    nMasterid?: string;
}

/**
 * POST upload/load-file (load file, upload redesign 2026-12-17; only when UPLOAD_RECORDS_ENABLED is on). The rows are
 * checked by UploadLoadFileService (allow-listed keys and details, lengths, the files of this batch).
 */
export class LoadFileRowsReq {
    @ApiProperty({ description: 'Case of the batch' })
    @IsItUUID()
    nCaseid: string;

    @ApiProperty({ description: 'Upload batch (UploadMaster)' })
    @IsItUUID()
    nUPid: string;

    @ApiProperty({ description: 'Section of the batch' })
    @IsItUUID()
    nSectionid: string;

    @ApiProperty({ description: 'Name of the load file (.xlsx or .csv), at most 260 characters' })
    @IsString()
    @MaxLength(260)
    fileName: string;

    @ApiProperty({ description: 'Size of the load file in bytes' })
    @IsInt()
    @Min(0)
    fileBytes: number;

    @ApiProperty({ description: 'SHA-256 of the load file (64 hexadecimal characters)' })
    @IsString()
    @MaxLength(64)
    fileSha256: string;

    @ApiProperty({ required: false, description: 'Sheet read (xlsx)' })
    @IsOptional()
    @IsString()
    @MaxLength(260)
    sheetName?: string;

    @ApiProperty({ required: false, enum: ['chosen', 'folder', 'zip'], description: 'Where the load file came from (default chosen)' })
    @IsOptional()
    @IsIn(['chosen', 'folder', 'zip'])
    source?: 'chosen' | 'folder' | 'zip';

    @ApiProperty({ required: false, description: 'Its place inside the folder or ZIP (required unless chosen)' })
    @IsOptional()
    @IsString()
    @MaxLength(2000)
    innerPath?: string;

    @ApiProperty({ description: 'Rows the page sends in all, over every part (1 to 200,000)' })
    @IsInt()
    @Min(1)
    @Max(200000)
    nRowsTotal: number;

    @ApiProperty({ description: 'Rows of this part (1 to 5,000): { rowNo, relPath, nUDid, entryPath?, match?, values }' })
    @IsArray()
    @ArrayMinSize(1)
    @ArrayMaxSize(5000)
    rows: Record<string, unknown>[];

    /** Written by JwtMiddleware (the token user); the caller is read from the token, never from here. */
    @IsItUUID()
    nMasterid?: string;
}

/** GET upload/load-file/results. */
export class LoadFileResultsQuery {
    @ApiProperty({ description: 'Case of the batch' })
    @IsItUUID()
    nCaseid: string;

    @ApiProperty({ description: 'Upload batch (UploadMaster)' })
    @IsItUUID()
    nUPid: string;

    @ApiProperty({ required: false, description: 'Page (from 1)' })
    @IsOptional()
    @Type(() => Number)
    @IsInt()
    @Min(1)
    nPage?: number;

    @ApiProperty({ required: false, description: 'Rows a page (1 to 1,000; default 200)' })
    @IsOptional()
    @Type(() => Number)
    @IsInt()
    @Min(1)
    @Max(1000)
    nPageSize?: number;

    /** Written by JwtMiddleware (the token user); the caller is read from the token, never from here. */
    @IsItUUID()
    nMasterid?: string;
}

/**
 * GET upload/load-file-original/list and /download (original load file, owner decision D1 2026-12-18; only when
 * UPLOAD_RECORDS_ENABLED is on). A Case Admin of the case or a Super Admin only (UploadLoadFileOriginalService).
 */
export class LoadFileOriginalQuery {
    @ApiProperty({ description: 'Case of the batch' })
    @IsUUID()
    nCaseid: string;

    @ApiProperty({ description: 'Upload batch (UploadMaster)' })
    @IsUUID()
    nUPid: string;

    /** Written by JwtMiddleware (the token user); the caller is read from the token, never from here. */
    @IsItUUID()
    nMasterid?: string;
}

export class LoadFileOriginalDownloadQuery extends LoadFileOriginalQuery {
    @ApiProperty({ required: false, description: 'The original to download (default: the newest of the batch)' })
    @IsOptional()
    @IsUUID()
    nOriginalid?: string;
}
