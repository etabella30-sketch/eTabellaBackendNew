import { FileValidateResponse } from "./chunk.interface";
import { OcrQuality } from "../services/ocr/ocr-quality";
import { ZipDuplicates } from "../services/zip/zip-duplicates";

export class jobDetail {
    nJobid: string;
    cPath: string;
    nUserid?: string;
    nCaseid: string;
    cStatus: string;
    nBundleid: string;
    nSectionid: string;
    identifier: string;
    converttype: string;
    bIsconvert: boolean;
    bIsocr: boolean;
    nOcrtype: number;
    /** Quick OCR (2026-12-17): from the unpacking job (JobMaster has no column for it); set by UnzipProcessor. */
    cOcrquality?: OcrQuality;
    /** ZIP duplicates (2026-12-17): from the unpacking job; sent to et_upload_unzip_extractation. */
    cDuplicates?: ZipDuplicates;
    nUPid: string;
    nUDid?: string;
    verificationResult?: FileValidateResponse;
    cName?: string
}
