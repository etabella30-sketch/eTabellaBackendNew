import { ForbiddenException } from '@nestjs/common';
import { plainToInstance } from 'class-transformer';
import { validate } from 'class-validator';

import { BundleCreationController } from '../../controllers/bundle/bundle-creation.controller';
import { paginationFilesReq } from '../../interfaces/bundle.management';
import { BundleCreationService } from './bundle-creation.service';

/**
 * GET bundles-creations/paginationfiles (Admin > Case > Documents, owner 2026-12-07): the files behind "not paginated"
 * and "without a tab reference" of the pagination strip, each with the folders it is in. Read only
 * (et_admin_pagination_files); super admin or Case Admin of the case only.
 */
const CASE = '6c3da821-9d87-4d9b-95c3-1c6e870d07fb';
const SECTION = '1e9becd0-c419-4fba-a0b6-cd0b438c8cbd';
const USER = '7c987b4c-8228-4254-b6ed-d265be6ffa23';
const DOC = '0c1e6a3e-8b2f-4c55-9a43-5b8f7c1d2e3f';
const FOLDER = '9b6b2c41-77aa-4d0e-a1f5-2c3d4e5f6a7b';

async function errorsOf(plain: Record<string, unknown>): Promise<string[]> {
  const dto = plainToInstance(paginationFilesReq, plain);
  const errors = await validate(dto, { whitelist: true, forbidNonWhitelisted: true });
  return errors.flatMap(e => Object.keys(e.constraints ?? {}).map(k => `${e.property}:${k}`));
}

describe('GET bundles-creations/paginationfiles — request', () => {
  it('accepts a case, a section and one of the two lists', async () => {
    expect(await errorsOf({ nCaseid: CASE, nSectionid: SECTION, cState: 'unnumbered', nMasterid: USER })).toEqual([]);
    expect(await errorsOf({ nCaseid: CASE, nSectionid: SECTION, cState: 'notab' })).toEqual([]);
  });

  it('refuses another list, a missing or broken id, and any other field', async () => {
    expect((await errorsOf({ nCaseid: CASE, nSectionid: SECTION, cState: 'all' })).some(e => e.startsWith('cState'))).toBe(true);
    expect((await errorsOf({ nCaseid: CASE, nSectionid: SECTION })).some(e => e.startsWith('cState'))).toBe(true);
    expect((await errorsOf({ nSectionid: SECTION, cState: 'notab' })).some(e => e.startsWith('nCaseid'))).toBe(true);
    expect((await errorsOf({ nCaseid: CASE, nSectionid: 'x', cState: 'notab' })).some(e => e.startsWith('nSectionid'))).toBe(true);
    expect((await errorsOf({ nCaseid: CASE, nSectionid: SECTION, cState: 'notab', nLimit: '5' })).length).toBeGreaterThan(0);
  });
});

describe('BundleCreationService.paginationFiles', () => {
  let db: { executeRef: jest.Mock; rowQuery: jest.Mock };
  let service: BundleCreationService;
  const row = {
    msg: 1, nTotal: 3, nBundledetailid: DOC, nBundleid: FOLDER, cFilename: 'PS-55.pdf', cTab: 'A8', cPage: '1-808',
    jPath: [{ id: FOLDER, name: 'Pleadings' }],
  };
  const query = { nCaseid: CASE, nSectionid: SECTION, cState: 'unnumbered' as const, nMasterid: USER };

  beforeEach(() => {
    db = {
      executeRef: jest.fn().mockResolvedValue({ success: true, data: [[row]] }),
      rowQuery: jest.fn().mockResolvedValue({ success: true, data: [] }),
    };
    service = new BundleCreationService(db as never, {} as never, {} as never, {} as never, {} as never);
  });

  it('refuses a user who is neither a super admin nor an admin of the case, without asking the database', async () => {
    await expect(service.paginationFiles(query, false)).rejects.toBeInstanceOf(ForbiddenException);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('gives a Case Admin of the case the files and the total, passing exactly the ids and the list', async () => {
    db.rowQuery.mockResolvedValue({ success: true, data: [{ '?column?': 1 }] });
    await expect(service.paginationFiles(query, false)).resolves.toEqual({
      msg: 1, total: 3,
      files: [{ nBundledetailid: DOC, nBundleid: FOLDER, cFilename: 'PS-55.pdf', cTab: 'A8', cPage: '1-808', jPath: [{ id: FOLDER, name: 'Pleadings' }] }],
    });
    expect(db.executeRef).toHaveBeenCalledWith('admin_pagination_files', { nCaseid: CASE, nSectionid: SECTION, nMasterid: USER, cState: 'unnumbered', nLimit: 500 });
  });

  it('no match: an empty list', async () => {
    db.executeRef.mockResolvedValueOnce({ success: true, data: [[]] });
    await expect(service.paginationFiles(query, true)).resolves.toEqual({ msg: 1, total: 0, files: [] });
    expect(db.rowQuery).not.toHaveBeenCalled();
  });

  it('passes a refusal of the database on, and a failure as msg -1', async () => {
    db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: -1, value: 'Section not found in this case' }]] });
    await expect(service.paginationFiles(query, true)).resolves.toEqual({ msg: -1, value: 'Section not found in this case' });
    db.executeRef.mockResolvedValueOnce({ success: false, error: 'boom' });
    await expect(service.paginationFiles(query, true)).resolves.toMatchObject({ msg: -1 });
  });
});

describe('BundleCreationController paginationfiles', () => {
  it('passes the super-admin flag the JWT middleware set', async () => {
    const service = { paginationFiles: jest.fn().mockResolvedValue({ msg: 1 }) };
    const controller = new BundleCreationController(service as never, {} as never);
    const q = { nCaseid: CASE, nSectionid: SECTION, cState: 'notab', nMasterid: USER } as never;
    await controller.paginationFiles(q, { isAdmin: true } as never);
    expect(service.paginationFiles).toHaveBeenCalledWith(q, true);
    await controller.paginationFiles(q, {} as never);
    expect(service.paginationFiles).toHaveBeenLastCalledWith(q, false);
  });
});
