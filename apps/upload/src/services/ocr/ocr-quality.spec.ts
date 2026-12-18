import 'reflect-metadata';
import { ArgumentMetadata, BadRequestException, ValidationPipe } from '@nestjs/common';
import { MergeChunksReq } from '../../interfaces/chunk.interface';
import { OCR_QUALITIES, ocrEngineFor, ocrOnField, ocrQuality, ocrQualityField } from './ocr-quality';

// Quick OCR (owner yes 2026-12-17): the upload page offers OCR quality "Standard (Recommended)" = PP-OCR, the accurate
// engine and the default, and "Quick" = Tesseract. The page names it in complete-upload as cOcrquality: 'standard' |
// 'quick'. Only the exact string 'quick' picks Tesseract; anything else, or nothing, is Standard (never refused, so a
// stray value cannot fail an upload, and never passed on as it came).

const NOT_QUICK: unknown[] = [undefined, null, '', 'standard', 'QUICK', 'Quick', ' quick', 'quick ', 'tesseract', 'ppocr',
    'gpu', 'quick;rm -rf /', 1, 0, true, {}, { cOcrquality: 'quick' }, ['quick']];

describe('ocrQuality: the allow-list', () => {
    it('knows two qualities, Standard first (the default)', () => {
        expect(OCR_QUALITIES).toEqual(['standard', 'quick']);
    });

    it("'quick' is Quick", () => {
        expect(ocrQuality('quick')).toBe('quick');
    });

    it.each(NOT_QUICK.map((v) => [v]))('%p is Standard', (value) => {
        expect(ocrQuality(value)).toBe('standard');
    });
});

describe('ocrEngineFor: the engine et_ocr3_start is asked for', () => {
    it("Quick runs Tesseract ('tesseract')", () => {
        expect(ocrEngineFor('quick')).toBe('tesseract');
    });

    it.each(NOT_QUICK.map((v) => [v]))("%p runs PP-OCR ('ppocr', today's engine)", (value) => {
        expect(ocrEngineFor(value)).toBe('ppocr');
    });
});

describe('ocrQualityField: what a queued job carries', () => {
    it('Quick is written down', () => {
        expect(ocrQualityField('quick')).toEqual({ cOcrquality: 'quick' });
    });

    it.each(NOT_QUICK.map((v) => [v]))('%p adds nothing (a Standard job stays as it was before Quick existed)', (value) => {
        expect(ocrQualityField(value)).toEqual({});
    });
});

// Owner decision D5 (2026-12-18): a ZIP's unpacking job also carries OCR on/off, so the job decides it and not a
// JobMaster row reused for the same path (zip-ocr-choice.spec.ts).
describe('ocrOnField: OCR on/off in the unpacking job', () => {
    it.each([[true], [false]])('%p is written down as it is', (value) => {
        expect(ocrOnField(value)).toEqual({ bIsocr: value });
    });

    it.each([[undefined], [null], ['true'], ['false'], [1], [0], [{}], [[true]]])('%p adds nothing (the job row decides, as before)', (value) => {
        expect(ocrOnField(value)).toEqual({});
    });
});

// complete-upload's body through the app's own ValidationPipe (main.ts: whitelist, forbidNonWhitelisted, transform).
describe('complete-upload body (MergeChunksReq) through the ValidationPipe of main.ts', () => {
    const pipe = new ValidationPipe({ whitelist: true, forbidNonWhitelisted: true, transform: true });
    const meta: ArgumentMetadata = { type: 'body', metatype: MergeChunksReq, data: '' };
    const body = (over: Record<string, unknown> = {}) => ({
        identifier: 'scan.pdf_7b1c2d3e-4f5a-4b6c-8d7e-9f0a1b2c3d4e', name: 'scan', filetype: 'pdf', cFilename: 'scan.pdf',
        totalChunks: 1, filesize: 10, nCaseid: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        nMasterid: '11111111-1111-4111-8111-111111111111', bIsocr: true, nOcrtype: 0, ...over,
    });

    it("accepts cOcrquality 'quick' and keeps it", async () => {
        const out: MergeChunksReq = await pipe.transform(body({ cOcrquality: 'quick' }), meta);
        expect(out.cOcrquality).toBe('quick');
    });

    it("accepts cOcrquality 'standard' and keeps it", async () => {
        const out: MergeChunksReq = await pipe.transform(body({ cOcrquality: 'standard' }), meta);
        expect(out.cOcrquality).toBe('standard');
    });

    it('a body without cOcrquality (every page today) is accepted as before: Standard', async () => {
        const out: MergeChunksReq = await pipe.transform(body(), meta);
        expect(out.cOcrquality).toBeUndefined();
        expect(ocrEngineFor(out.cOcrquality)).toBe('ppocr');
    });

    it.each([['tesseract'], ['QUICK'], [42], [{ evil: 'x'.repeat(50) }], [['quick']]])(
        'an unknown cOcrquality %p does not fail the upload and is stored as Standard, never as sent',
        async (value) => {
            const out: MergeChunksReq = await pipe.transform(body({ cOcrquality: value }), meta);
            expect(out.cOcrquality).toBe('standard');
        });

    it('the other fields are still checked (a sample: a bad case id is refused)', async () => {
        await expect(pipe.transform(body({ cOcrquality: 'quick', nCaseid: 'not-a-uuid' }), meta)).rejects.toBeInstanceOf(BadRequestException);
    });
});
