import { ApiProperty } from '@nestjs/swagger';
import { ArrayMaxSize, IsArray, IsIn, IsOptional, IsString, MaxLength } from 'class-validator';
import { IsItUUID } from '@app/global/decorator/is-uuid-nullable.decorator';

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
