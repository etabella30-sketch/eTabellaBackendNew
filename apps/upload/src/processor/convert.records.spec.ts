/**
 * D13 "Keep both" conversion and the load file (upload redesign 2026-12-17): the PDF copy is a document of its own, so
 * once it is stored the after-saved listeners hear of it (the load file's details go on the original AND the copy).
 * A conversion that replaces the document ('C') is the same document the upload already reported; a conversion that
 * failed (the original kept) is no new document. Records absent or off: nothing changes.
 */
jest.mock('../services/convert/convert.service', () => ({ ConvertService: class ConvertService {} }));
import { promises as fs } from 'fs';
import { ConvertProcessor } from './convert.processor';

const ORIGINAL = '11111111-1111-4111-8111-111111111111';
const COPY = '12121212-1111-4111-8111-111111111111';
const UPLOAD = '22222222-2222-4222-8222-222222222222';
const ACTOR = '33333333-3333-4333-8333-333333333333';
const CASE = '44444444-4444-4444-8444-444444444444';
const DETAIL = '77777777-7777-4777-8777-777777777777';

function fixture(converttype: 'B' | 'C', records?: any) {
  const config = { get: (key: string) => key === 'ASSETS' ? '/fixtures' : '' };
  const utility = { emit: jest.fn() };
  const log = { info: jest.fn(), error: jest.fn() };
  const verification = { verifyFile: jest.fn().mockResolvedValue({ isValidate: true, totalpages: 2, pagerotation: 0 }) };
  const saved = { msg: 1, nBundledetailid: converttype === 'B' ? COPY : ORIGINAL };
  const fileInfo = {
    updateFileInfo: jest.fn().mockResolvedValue(saved), updateConvertFileInfo: jest.fn().mockResolvedValue(saved),
    findConvertedDocument: jest.fn().mockResolvedValue(null), findUploadDocument: jest.fn().mockResolvedValue(ORIGINAL),
    replaceFIleDetail: jest.fn().mockResolvedValue({ msg: 1 }),
  };
  const convert = { downloadFileToDisk: jest.fn(), convertLog: jest.fn(), filedataProcess: jest.fn(async () => true) };
  const copy = { copyFile: jest.fn().mockResolvedValue(true) };
  const queue = { add: jest.fn().mockResolvedValue({}) };
  const processor = new ConvertProcessor(config as any, utility as any, log as any, verification as any, fileInfo as any,
    convert as any, copy as any, queue as any, queue as any, records);
  const conversion = jest.spyOn(processor as any, 'convertToPdf').mockResolvedValue(true);
  const job: any = {
    id: 'job-1',
    data: { cPath: 'doc/native.docx', nBundledetailid: converttype === 'C' ? ORIGINAL : null,
      data: { identifier: 'op', nCaseid: CASE, nUPid: UPLOAD, nUDid: DETAIL, nMasterid: ACTOR, name: 'native', cFilename: 'native.docx', converttype } },
  };
  job.update = jest.fn(async (next: any) => { job.data = next; });
  return { processor, conversion, job };
}

function fakeRecords(enabled = true) {
  return {
    enabled,
    later: jest.fn((_what: string, work: () => Promise<unknown>) => { if (enabled) void work(); }),
    afterSaved: jest.fn(async () => undefined),
  };
}

beforeEach(() => {
  jest.spyOn(fs, 'access').mockResolvedValue(undefined);
  jest.spyOn(fs, 'stat').mockResolvedValue({ size: 12 } as never);
  jest.spyOn(fs, 'rm').mockResolvedValue(undefined);
  jest.spyOn(console, 'log').mockImplementation(() => undefined);
  jest.spyOn(console, 'error').mockImplementation(() => undefined);
});
afterEach(() => jest.restoreAllMocks());

it('Keep both: the stored PDF copy is told to the after-saved listeners (in the background)', async () => {
  const records = fakeRecords();
  const f = fixture('B', records);
  await expect(f.processor.handleConvert(f.job)).resolves.toBe(true);
  expect(records.later).toHaveBeenCalledTimes(1);
  expect(records.afterSaved).toHaveBeenCalledWith(expect.objectContaining({
    nCaseid: CASE, nUPid: UPLOAD, nUDid: DETAIL, nBundledetailid: COPY, nMasterid: ACTOR,
  }));
});

it('Convert (replace): the same document, not told again', async () => {
  const records = fakeRecords();
  const f = fixture('C', records);
  await expect(f.processor.handleConvert(f.job)).resolves.toBe(true);
  expect(records.afterSaved).not.toHaveBeenCalled();
});

it('conversion failed (original kept): no new document, not told', async () => {
  const records = fakeRecords();
  const f = fixture('B', records);
  f.conversion.mockResolvedValue(false);
  await expect(f.processor.handleConvert(f.job)).resolves.toBe(false);
  expect(records.afterSaved).not.toHaveBeenCalled();
});

it('records off or absent: nothing', async () => {
  const off = fakeRecords(false);
  await expect(fixture('B', off).processor.handleConvert(fixture('B', off).job)).resolves.toBe(true);
  expect(off.afterSaved).not.toHaveBeenCalled();
  const f = fixture('B');
  await expect(f.processor.handleConvert(f.job)).resolves.toBe(true);
});

it('a listener that fails never fails the conversion', async () => {
  const records = fakeRecords();
  records.later.mockImplementation(() => { throw new Error('should be swallowed'); });
  const f = fixture('B', records);
  await expect(f.processor.handleConvert(f.job)).resolves.toBe(true);
});
