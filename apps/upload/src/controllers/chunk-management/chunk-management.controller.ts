import { Controller, Post, Body, Get, Query, UseInterceptors, UploadedFile } from '@nestjs/common';
import { ChunksUploadService } from '../../services/chunks-upload/chunks-upload.service';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { ChunkStatus, ChunkStatusReq, MergeChunksReq, UploadJob, UploadResponce, uploadStatusSet } from '../../interfaces/chunk.interface';
import { FileInterceptor } from '@nestjs/platform-express';
import { AuthCaller, UploadCaller } from '../../auth/upload-access';
import { chunkPartMulterLimits } from '../../utility/upload-size-limits';


@ApiBearerAuth('JWT')
@ApiTags('upload')
@Controller('upload')
export class ChunkManagementController {

    constructor(private readonly chunkService: ChunksUploadService) {
    }



    @Post('set-upload-status')
    async setUploadProperty(@Body() body: uploadStatusSet, @AuthCaller() caller: UploadCaller): Promise<any> {
        return await this.chunkService.setUploadStatus(body, caller);
    }

    @Get('status')
    async checkUploadedChunks(@Query() query: ChunkStatusReq, @AuthCaller() caller: UploadCaller): Promise<ChunkStatus> {
        const { identifier,nUPid,nCaseid, cPath, cTotal, nUDid } = query;
        // nUDid (optional, upload records): looked at only when UPLOAD_RECORDS_ENABLED is on.
        return await this.chunkService.checkExistingChunks(identifier,nUPid,nCaseid, cPath, cTotal, caller, nUDid);
    }

    @Post('upload-chunk')
    // BT-6: multer stops a part over the part limit while it arrives (this route only; the storage stays the module's).
    @UseInterceptors(FileInterceptor('file', { limits: chunkPartMulterLimits() }))
    async uploadChunk(@UploadedFile() file: Express.Multer.File, @Body() body: any, @AuthCaller() caller: UploadCaller): Promise<UploadResponce> {
        return await this.chunkService.saveChunk(file, body, caller);
    }


    @Post('complete-upload')
    async completeUpload(@Body() body: MergeChunksReq, @AuthCaller() caller: UploadCaller): Promise<any> { // { identifier: string, totalChunks: number }
        // console.log('Query:', body)
        return await this.chunkService.completeUpload(body, caller);
    }



    
    @Post('upload-job')
    async uploadJob(@Body() body: UploadJob, @AuthCaller() caller: UploadCaller): Promise<any> {
        return await this.chunkService.uploadJob(body, caller);
    }


}
