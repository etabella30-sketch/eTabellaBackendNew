import { Injectable, Optional } from '@nestjs/common';
import { promises as fsPromises } from 'fs';
import { sha256OfFile } from '../../utility/upload-parts';
import { UploadRecordsService } from '../upload-records/upload-records.service';
import { FileValidateResponse } from '../../interfaces/chunk.interface';
import { jobDetail } from '../../interfaces/unzip.interface';
import { filecopyService } from '../filecopy/filecopy.service';
import { LogService } from '@app/global/utility/log/log.service';
import { VerifypdfService } from '../verifypdf/verifypdf.service';
import { ConvertService } from '../convert/convert.service';
import { OcrService } from '../ocr/ocr.service';
import { ConfigService } from '@nestjs/config';
import { EmailService } from '../convert/email/email.service';
import { uploadOcrJob } from '../ocr/ocr-handoff';

@Injectable()
export class MovetoS3Service {

    fTypes = ['doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'jpg', 'jpeg', 'png', 'bmp', 'gif', 'tiff', 'zip', 'msg'];
    constructor(private fileService: filecopyService, private readonly fileVerificationService: VerifypdfService,
        private readonly logService: LogService,
        private convertService: ConvertService, private ocrService: OcrService,
        private emailS: EmailService,
        private config: ConfigService,
        // Upload records (2026-12-17, UPLOAD_RECORDS_ENABLED): absent or off, nothing below changes.
        @Optional() private readonly records?: UploadRecordsService) {

    }


    async MovingToS3(jobDetail: jobDetail, converttype: string, item: any, Fpath, nativePath?: string, isNewFile?: boolean, checkpoint?: (item?: any) => Promise<void>): Promise<any> {
        // filecopy-process
        converttype = converttype == 'N' ? null : converttype;



        try {
            let c_status = false;
            if (converttype == 'C' && !this.isPdfFile(item.cSavepath)) {
                console.log('Call convert', item.cSavepath);
                c_status = await this.convert(jobDetail, item);
                if (!c_status) {
                    jobDetail.cStatus = 'CF';
                } else {
                    Fpath = `${this.config.get('ASSETS')}${item.cSavepath}`;
                    // Upload records on: the converted PDF's size and SHA-256, before the copy removes it from the disk.
                    if (this.records?.enabled) item._zipConverted = await this.convertedHash(Fpath);
                }
            }


            const verificationResult: FileValidateResponse = await this.fileVerificationService.verifyFile(Fpath, true);
            console.log('Verification complete:', verificationResult);
            jobDetail.verificationResult = verificationResult;
            try {
                this.logService.info(`Verification : ${JSON.stringify(verificationResult)} `, `upload/${jobDetail.nUPid}/${jobDetail.identifier}`)
            } catch (error) {
            }

            item = Object.assign(item, verificationResult)


            // Save the resolved converted resource before storage so a Bull retry reuses its ID.
            // BT-2: this entry only (the ZIP unpack saves it beside the job, not the whole list).
            if (checkpoint) await checkpoint(item);
            const copied = await this.fileService.copyFile(item.cSavepath, converttype, nativePath, item.nNewBundledetailid ?? item.nBundledetailid, null, null, null, jobDetail.nUPid);
            if (copied !== true) throw new Error('File storage copy failed');

            // OCR plan item 2f: queued after the copy, because the 3.0 OCR worker reads the stored copy.
            if (jobDetail.bIsocr && converttype !='B') {
                const status = await this.ocr(jobDetail, { ...item, nBundledetailid: item.nNewBundledetailid ?? item.nBundledetailid });
                if (!status) jobDetail.cStatus = 'OF';
            }

            // if(isNewFile) // insert into db

        } catch (error) {
            throw error;
        }


        return true;
    }




    async convert(jobDetail: jobDetail, item): Promise<boolean> {
        // console.log('Step 1 Convert', item.cSavepath)
        try {
            // console.log('item - ', item, jobDetail);
            let filetype = item.cSavepath.split('.').pop()?.toLowerCase();
            this.convertService.convertLog(jobDetail.nUserid, jobDetail.converttype == 'B' ? null : item.nBundledetailid, jobDetail.nUDid, 'P');
            if (filetype && this.fTypes.includes(filetype)) {
                const newPath = item.cSavepath?.toLowerCase().replace(`.${filetype}`, '.pdf');
                // convertToPdf(inputFile: string, outputFile: string, identifier, nMasterid, cFilename): Promise<boolean> {

                this.logService.info(`Task processed - Convert start ${this.config.get('ASSETS')}${item.cSavepath} to ${this.config.get('ASSETS')}${newPath} `, `upload/${jobDetail.nUPid}/${jobDetail.identifier}`);
                const status = await this.convertService.convertToPdf(`${this.config.get('ASSETS')}${item.cSavepath}`, `${this.config.get('ASSETS')}${newPath}`, jobDetail.identifier, jobDetail.nUserid, item.name || item.filename, jobDetail.nUPid, { nBundledetailid: item.nBundledetailid, nUDid: jobDetail.nUDid });
                this.logService.info(`Task processed - Convert end ${this.config.get('ASSETS')}${item.cSavepath} to ${this.config.get('ASSETS')}${newPath} status - ${status}`, `upload/${jobDetail.nUPid}/${jobDetail.identifier}`);
                if (status) {
                    item.cSavepath = newPath;
                    // this.fileService();
                    let data = Object.assign(item, jobDetail)
                    let isValidUpdate = true;
                    this.logService.info(`Task processed - confert update to db  new path ${this.config.get('ASSETS')}${newPath} for ${jobDetail.converttype == 'B' ? null : item.nBundledetailid}`, `upload/${jobDetail.nUPid}/${jobDetail.identifier}`);

                    const saved = await this.convertService.filedataProcess(item, data, item.nNewBundledetailid ?? (jobDetail.converttype == 'B' ? null : item.nBundledetailid), `${this.config.get('ASSETS')}${newPath}`, newPath, isValidUpdate)
                    if (saved !== true) throw new Error('Failed to save converted file information');
                    return true;
                } else {
                    return false;
                }
            }
            if ((/\.(msg)$/i.test(item.cSavepath))) {
                const newPath = item.cSavepath?.toLowerCase().replace(`.${filetype}`, '.pdf');
                let data = Object.assign(item, jobDetail);
                this.logService.info(`Task processed - Convert start ${this.config.get('ASSETS')}${item.cSavepath} to ${this.config.get('ASSETS')}${newPath} `, `upload/${jobDetail.nUPid}/${jobDetail.identifier}`);
                // const statusE = await this.convertService.convertEmail(jobDetail.nCaseid, item.nBundledetailid, `${this.config.get('ASSETS')}${item.cSavepath}`, `${this.config.get('ASSETS')}${newPath}`, data)

                const dirPath = `/doc/case${jobDetail.nCaseid}`;
                const dataf = { dirPath: dirPath, cPath: `${this.config.get('ASSETS')}${item.cSavepath}`, cOutputpath: `${this.config.get('ASSETS')}${newPath}`, nId: item.nBundledetailid, nCaseid: jobDetail.nCaseid };
                const statusE = await this.emailS.getemailparse(dataf, data.converttype);
                this.logService.info(`Task processed - Convert end ${this.config.get('ASSETS')}${item.cSavepath} to ${this.config.get('ASSETS')}${newPath} status - ${statusE}`, `upload/${jobDetail.nUPid}/${jobDetail.identifier}`);
                if (statusE) {
                    item.cSavepath = newPath;
                    // this.fileService();
                    let data = Object.assign(item, jobDetail)
                    let isValidUpdate = true;
                    this.logService.info(`Task processed - confert update to db  new path ${this.config.get('ASSETS')}${newPath} for ${jobDetail.converttype == 'B' ? null : item.nBundledetailid}`, `upload/${jobDetail.nUPid}/${jobDetail.identifier}`);
                    const saved = await this.convertService.filedataProcess(item, data, item.nNewBundledetailid ?? (jobDetail.converttype == 'B' ? null : item.nBundledetailid), `${this.config.get('ASSETS')}${newPath}`, newPath, isValidUpdate)
                    if (saved !== true) throw new Error('Failed to save converted file information');
                    return true;
                } else {
                    return false;
                }
            } else {
                return false;
            }
        } catch (error) {
            throw error;
        }
    }



    /**
     * Queues the 3.0 OCR start of a stored PDF entry (OCR plan item 2f). False when it is not a PDF or cannot be
     * queued: the entry stays stored (no second copy) and is marked OCR failed; its text can be read later from
     * Documents > OCR.
     */
    async ocr(jobDetail: jobDetail, item): Promise<boolean> {
        if (!/\.(pdf)$/i.test(item.cSavepath ?? '')) return false;
        const where = `upload/${jobDetail.nUPid}/${jobDetail.identifier}`;
        try {
            await this.ocrService.ocrQueue(uploadOcrJob({
                nCaseid: jobDetail.nCaseid, nBundledetailid: item.nBundledetailid, nMasterid: jobDetail.nUserid,
                identifier: jobDetail.identifier, nUDid: jobDetail.nUDid, nUPid: jobDetail.nUPid,
                cOcrquality: jobDetail.cOcrquality,
            }));
            this.logService.info(`OCR start queued for ${item.nBundledetailid}`, where);
            return true;
        } catch (error) {
            this.logService.error(`OCR start for ${item.nBundledetailid} could not be queued: ${(error as Error)?.message ?? error}`, where);
            return false;
        }
    }



    /** Upload records: size and SHA-256 of a converted file (it is new: read once); null when it cannot be read. */
    private async convertedHash(file: string): Promise<{ bytes: number; sha256: string } | null> {
        try {
            const bytes = (await fsPromises.stat(file)).size;
            return { bytes, sha256: await sha256OfFile(file) };
        } catch (error) {
            this.records?.warn(`converted file not hashed: ${(error as Error)?.message ?? error}`);
            return null;
        }
    }

    isPdfFile(path) {
        try {
            return path.split('.').pop().toLowerCase() == 'pdf';
        }
        catch (error) {
            return false;
        }
    }
}
