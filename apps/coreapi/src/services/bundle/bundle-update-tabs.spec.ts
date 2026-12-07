import { BadRequestException, ForbiddenException } from '@nestjs/common';
import { plainToInstance } from 'class-transformer';
import { validate } from 'class-validator';

import { updateTabsReq, UPDATE_TABS_MAX, UPDATE_TAB_MAX } from '../../interfaces/bundle.management';
import { BundleCreationService } from './bundle-creation.service';

const CASE = '6c3da821-9d87-4d9b-95c3-1c6e870d07fb';
const SECTION = '1e9becd0-c419-4fba-a0b6-cd0b438c8cbd';
const USER = '7c987b4c-8228-4254-b6ed-d265be6ffa23';
const id = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, '0')}`;

/** What the ValidationPipe of coreapi does (whitelist + forbidNonWhitelisted + transform). */
async function errorsOf(plain: Record<string, unknown>): Promise<string[]> {
  const dto = plainToInstance(updateTabsReq, plain);
  const errors = await validate(dto, { whitelist: true, forbidNonWhitelisted: true });
  const flat = (es: typeof errors, at = ''): string[] =>
    es.flatMap(e => [...Object.keys(e.constraints ?? {}).map(k => `${at}${e.property}:${k}`), ...flat(e.children ?? [], `${at}${e.property}.`)]);
  return flat(errors);
}

const good = () => ({
  nCaseid: CASE,
  nSectionid: SECTION,
  jTabs: [{ nBundledetailid: id(1), cTab: 'A1' }, { nBundledetailid: id(2), cTab: '' }],
  nMasterid: USER,
});

describe('POST bundles-creations/updatetabs — request', () => {
  it('accepts a case, a section and a list of document ids with their tab references', async () => {
    expect(await errorsOf(good())).toEqual([]);
    expect(await errorsOf({ ...good(), cSource: 'tabs.xlsx' })).toEqual([]);
  });

  it('refuses a request without a case, a section or a list', async () => {
    const { nCaseid, ...noCase } = good();
    const { nSectionid, ...noSection } = good();
    const { jTabs, ...noList } = good();
    expect((await errorsOf(noCase)).some(e => e.startsWith('nCaseid'))).toBe(true);
    expect((await errorsOf(noSection)).some(e => e.startsWith('nSectionid'))).toBe(true);
    expect((await errorsOf(noList)).some(e => e.startsWith('jTabs'))).toBe(true);
  });

  it('refuses an empty list and a list longer than the limit', async () => {
    expect((await errorsOf({ ...good(), jTabs: [] })).some(e => e.startsWith('jTabs'))).toBe(true);
    const many = Array.from({ length: UPDATE_TABS_MAX + 1 }, (_, i) => ({ nBundledetailid: id(i), cTab: `T${i}` }));
    expect((await errorsOf({ ...good(), jTabs: many })).some(e => e.startsWith('jTabs'))).toBe(true);
    expect(await errorsOf({ ...good(), jTabs: many.slice(0, UPDATE_TABS_MAX) })).toEqual([]);
  });

  it('refuses a row that is not a document id with a tab reference of at most the column size', async () => {
    expect((await errorsOf({ ...good(), jTabs: [{ nBundledetailid: 'x', cTab: 'A' }] })).length).toBeGreaterThan(0);
    expect((await errorsOf({ ...good(), jTabs: [{ nBundledetailid: id(1) }] })).length).toBeGreaterThan(0);
    expect((await errorsOf({ ...good(), jTabs: [{ nBundledetailid: id(1), cTab: 7 }] })).length).toBeGreaterThan(0);
    expect((await errorsOf({ ...good(), jTabs: [{ nBundledetailid: id(1), cTab: 'x'.repeat(UPDATE_TAB_MAX + 1) }] })).length).toBeGreaterThan(0);
    expect(await errorsOf({ ...good(), jTabs: [{ nBundledetailid: id(1), cTab: 'x'.repeat(UPDATE_TAB_MAX) }] })).toEqual([]);
    expect((await errorsOf({ ...good(), jTabs: [{ nBundledetailid: id(1), cTab: 'A', cName: 'other column' }] })).length).toBeGreaterThan(0);
  });

  it('refuses any other field (no way to name another column)', async () => {
    expect((await errorsOf({ ...good(), column: '["Name","cFilename"]' })).length).toBeGreaterThan(0);
  });
});

describe('BundleCreationService.updateFileTabs', () => {
  let db: { executeRef: jest.Mock; rowQuery: jest.Mock };
  let service: BundleCreationService;

  beforeEach(() => {
    db = {
      executeRef: jest.fn().mockResolvedValue({ success: true, data: [[{ msg: 1, value: 'Updated', nChanged: 1, rows: [{ nBundledetailid: id(1), cTab: 'A1' }] }]] }),
      rowQuery: jest.fn().mockResolvedValue({ success: true, data: [] }),
    };
    service = new BundleCreationService(db as never, {} as never, {} as never, {} as never, {} as never);
  });

  const body = () => plainToInstance(updateTabsReq, good());

  it('refuses a user who is neither a super admin nor the admin of this case, and asks the database nothing else', async () => {
    await expect(service.updateFileTabs(body(), false)).rejects.toBeInstanceOf(ForbiddenException);
    expect(db.rowQuery).toHaveBeenCalledWith(expect.stringContaining('"TeamRelation"'), [CASE, USER, expect.any(String)]);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('refuses when the caller is not known', async () => {
    const b = body();
    b.nMasterid = undefined;
    await expect(service.updateFileTabs(b, false)).rejects.toBeInstanceOf(ForbiddenException);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('lets the admin of the case save', async () => {
    db.rowQuery.mockResolvedValue({ success: true, data: [{ '?column?': 1 }] });
    const res = await service.updateFileTabs(body(), false);
    expect(res).toEqual({ msg: 1, value: 'Updated', nChanged: 1, rows: [{ nBundledetailid: id(1), cTab: 'A1' }] });
  });

  it('lets a super admin save without the case-admin lookup, and hands the list to the procedure as given', async () => {
    await service.updateFileTabs(body(), true);
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(db.executeRef).toHaveBeenCalledWith('admin_update_bundle_tabs', {
      nCaseid: CASE,
      nSectionid: SECTION,
      nMasterid: USER,
      cSource: null,
      jTabs: [{ nBundledetailid: id(1), cTab: 'A1' }, { nBundledetailid: id(2), cTab: '' }],
    });
  });

  it('refuses the same document twice in one list before the database is asked', async () => {
    const b = body();
    b.jTabs = [{ nBundledetailid: id(1), cTab: 'A' }, { nBundledetailid: id(1).toUpperCase(), cTab: 'B' }];
    await expect(service.updateFileTabs(b, true)).rejects.toBeInstanceOf(BadRequestException);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('passes on the reason when the procedure refuses the list, and says so when the call itself fails', async () => {
    db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: -1, value: '1 document is not in this case.' }]] });
    expect(await service.updateFileTabs(body(), true)).toEqual({ msg: -1, value: '1 document is not in this case.' });

    db.executeRef.mockResolvedValueOnce({ success: false, error: 'boom' });
    expect(await service.updateFileTabs(body(), true)).toEqual({ msg: -1, value: 'Failed to update the tab references' });

    db.executeRef.mockResolvedValueOnce({ success: true, data: [[]] });
    expect(await service.updateFileTabs(body(), true)).toEqual({ msg: -1, value: 'Failed to update the tab references' });
  });
});
