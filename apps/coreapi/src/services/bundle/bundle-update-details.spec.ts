import { BadRequestException, ForbiddenException } from '@nestjs/common';
import { plainToInstance } from 'class-transformer';
import { validate } from 'class-validator';

import { updateDetailsReq, UPDATE_DETAILS_MAX } from '../../interfaces/bundle.management';
import { BundleCreationService } from './bundle-creation.service';

const CASE = '6c3da821-9d87-4d9b-95c3-1c6e870d07fb';
const SECTION = '1e9becd0-c419-4fba-a0b6-cd0b438c8cbd';
const USER = '7c987b4c-8228-4254-b6ed-d265be6ffa23';
const id = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, '0')}`;

/** What the ValidationPipe of coreapi does (whitelist + forbidNonWhitelisted + transform). */
async function errorsOf(plain: Record<string, unknown>): Promise<string[]> {
  const dto = plainToInstance(updateDetailsReq, plain);
  const errors = await validate(dto, { whitelist: true, forbidNonWhitelisted: true });
  const flat = (es: typeof errors, at = ''): string[] =>
    es.flatMap(e => [...Object.keys(e.constraints ?? {}).map(k => `${at}${e.property}:${k}`), ...flat(e.children ?? [], `${at}${e.property}.`)]);
  return flat(errors);
}

const good = () => ({
  nCaseid: CASE,
  nSectionid: SECTION,
  jFiles: [
    { nBundledetailid: id(1), cTab: '7', cFilename: 'One.pdf' },
    { nBundledetailid: id(2), cExhibitno: '', dIntrestDt: '2025-02-03', cDescription: 'Opening speech', cAuthor: '' },
  ],
  jFolders: [{ nBundleid: id(9), cBundletag: 'A2' }],
  nMasterid: USER,
});

describe('POST bundles-creations/updatedetails — request', () => {
  it('accepts files with any of the seven columns, folders with a reference, and either list empty', async () => {
    expect(await errorsOf(good())).toEqual([]);
    expect(await errorsOf({ ...good(), jFolders: [] })).toEqual([]);
    expect(await errorsOf({ ...good(), jFiles: [] })).toEqual([]);
    expect(await errorsOf({ ...good(), cSource: 'Edit columns' })).toEqual([]);
  });

  it('refuses a request without a case, a section or the lists', async () => {
    for (const key of ['nCaseid', 'nSectionid', 'jFiles', 'jFolders'] as const) {
      const plain: Record<string, unknown> = good();
      delete plain[key];
      expect((await errorsOf(plain)).some(e => e.startsWith(key))).toBe(true);
    }
  });

  it('refuses values longer than their column, ids that are not ids, and more rows than the limit', async () => {
    const f = (extra: Record<string, unknown>) => ({ ...good(), jFiles: [{ nBundledetailid: id(1), ...extra }] });
    expect((await errorsOf(f({ cTab: 'x'.repeat(51) }))).some(e => e.includes('cTab'))).toBe(true);
    expect((await errorsOf(f({ cFilename: 'x'.repeat(501) }))).some(e => e.includes('cFilename'))).toBe(true);
    expect((await errorsOf(f({ cExhibitno: 'x'.repeat(101) }))).some(e => e.includes('cExhibitno'))).toBe(true);
    expect((await errorsOf(f({ dIntrestDt: 'x'.repeat(251) }))).some(e => e.includes('dIntrestDt'))).toBe(true);
    expect((await errorsOf({ ...good(), jFolders: [{ nBundleid: id(9), cBundletag: 'x'.repeat(51) }] })).some(e => e.includes('cBundletag'))).toBe(true);
    expect((await errorsOf({ ...good(), jFiles: [{ nBundledetailid: 'x', cTab: 'A' }] })).some(e => e.includes('nBundledetailid'))).toBe(true);
    const many = Array.from({ length: UPDATE_DETAILS_MAX + 1 }, (_, i) => ({ nBundledetailid: id(i), cTab: 'A' }));
    expect((await errorsOf({ ...good(), jFiles: many })).some(e => e.startsWith('jFiles'))).toBe(true);
  });

  it('takes Description and Author too (batch file in Excel, owner 2026-12-14), up to their column sizes', async () => {
    const f = (extra: Record<string, unknown>) => ({ ...good(), jFiles: [{ nBundledetailid: id(1), ...extra }] });
    expect(await errorsOf(f({ cDescription: 'x'.repeat(1000), cAuthor: 'x'.repeat(250) }))).toEqual([]);
    expect(await errorsOf(f({ cDescription: '', cAuthor: '' }))).toEqual([]);
    expect((await errorsOf(f({ cDescription: 'x'.repeat(1001) }))).some(e => e.includes('cDescription'))).toBe(true);
    expect((await errorsOf(f({ cAuthor: 'x'.repeat(251) }))).some(e => e.includes('cAuthor'))).toBe(true);
    expect((await errorsOf(f({ cAuthor: 7 }))).some(e => e.includes('cAuthor'))).toBe(true);
  });

  it('takes up to 3,000 rows at once (one batch file), no more', async () => {
    expect(UPDATE_DETAILS_MAX).toBe(3000);
    const most = Array.from({ length: UPDATE_DETAILS_MAX }, (_, i) => ({ nBundledetailid: id(i), cTab: 'A' }));
    expect(await errorsOf({ ...good(), jFiles: most, jFolders: [] })).toEqual([]);
  });

  it('refuses any other field: no status, path, page numbers or kind can be set this way', async () => {
    for (const extra of [{ cStatus: 'D' }, { cPath: 'x' }, { cRefpage: '1-2' }, { cFiletype: 'PDF' }, { cDesc: 'x' }]) {
      expect((await errorsOf({ ...good(), jFiles: [{ nBundledetailid: id(1), ...extra }] })).length).toBeGreaterThan(0);
    }
    expect((await errorsOf({ ...good(), jFolders: [{ nBundleid: id(9), cBundlename: 'x' }] })).length).toBeGreaterThan(0);
  });
});

describe('BundleCreationService.updateFileDetails', () => {
  let db: { executeRef: jest.Mock; rowQuery: jest.Mock };
  let service: BundleCreationService;
  const saved = { msg: 1, value: 'Updated', nChanged: 3, jFiles: [], jFolders: [] };

  beforeEach(() => {
    db = {
      executeRef: jest.fn().mockResolvedValue({ success: true, data: [[saved]] }),
      rowQuery: jest.fn().mockResolvedValue({ success: true, data: [] }),
    };
    service = new BundleCreationService(db as never, {} as never, {} as never, {} as never, {} as never);
  });

  const body = () => plainToInstance(updateDetailsReq, good());

  it('refuses a user who is neither a super admin nor the admin of this case', async () => {
    await expect(service.updateFileDetails(body(), false)).rejects.toBeInstanceOf(ForbiddenException);
    expect(db.rowQuery).toHaveBeenCalledWith(expect.stringContaining('"TeamRelation"'), [CASE, USER, expect.any(String)]);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('lets the admin of the case save', async () => {
    db.rowQuery.mockResolvedValue({ success: true, data: [{ '?column?': 1 }] });
    expect(await service.updateFileDetails(body(), false)).toEqual(saved);
  });

  it('hands the procedure only the columns each row sends (a column left out is not changed)', async () => {
    await service.updateFileDetails(body(), true);
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).toHaveBeenCalledWith('admin_update_bundle_details', {
      nCaseid: CASE,
      nSectionid: SECTION,
      nMasterid: USER,
      cSource: null,
      jFiles: [
        { nBundledetailid: id(1), cTab: '7', cFilename: 'One.pdf' },
        { nBundledetailid: id(2), cExhibitno: '', dIntrestDt: '2025-02-03', cDescription: 'Opening speech', cAuthor: '' },
      ],
      jFolders: [{ nBundleid: id(9), cBundletag: 'A2' }],
    });
  });

  it('refuses an empty request and the same file twice before the database is asked', async () => {
    const empty = body();
    empty.jFiles = [];
    empty.jFolders = [];
    await expect(service.updateFileDetails(empty, true)).rejects.toBeInstanceOf(BadRequestException);
    const twice = body();
    twice.jFiles = [{ nBundledetailid: id(1), cTab: 'A' }, { nBundledetailid: id(1).toUpperCase(), cTab: 'B' }];
    await expect(service.updateFileDetails(twice, true)).rejects.toBeInstanceOf(BadRequestException);
    const tooMany = body();
    tooMany.jFiles = Array.from({ length: UPDATE_DETAILS_MAX }, (_, i) => ({ nBundledetailid: id(i), cTab: 'A' }));
    await expect(service.updateFileDetails(tooMany, true)).rejects.toBeInstanceOf(BadRequestException);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('passes on the reason when the procedure refuses, and says so when the call itself fails', async () => {
    db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: -1, value: 'A file name cannot be empty.' }]] });
    expect(await service.updateFileDetails(body(), true)).toEqual({ msg: -1, value: 'A file name cannot be empty.' });
    db.executeRef.mockResolvedValueOnce({ success: false, error: 'boom' });
    expect(await service.updateFileDetails(body(), true)).toEqual({ msg: -1, value: 'Failed to save the changes' });
  });
});
