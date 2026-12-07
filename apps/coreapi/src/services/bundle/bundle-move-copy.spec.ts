import { BadRequestException, ForbiddenException } from '@nestjs/common';
import { plainToInstance } from 'class-transformer';
import { validate } from 'class-validator';

import { moveCopyFilesReq, MOVE_COPY_MAX } from '../../interfaces/bundle.management';
import { BundleCreationService } from './bundle-creation.service';

const CASE = '6c3da821-9d87-4d9b-95c3-1c6e870d07fb';
const SECTION = '1e9becd0-c419-4fba-a0b6-cd0b438c8cbd';
const FOLDER = '2f1c6c51-7b55-4b0f-9d33-5d1b0f8f7a11';
const USER = '7c987b4c-8228-4254-b6ed-d265be6ffa23';
const id = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, '0')}`;

/** What the ValidationPipe of coreapi does (whitelist + forbidNonWhitelisted + transform). */
async function errorsOf(plain: Record<string, unknown>): Promise<string[]> {
  const dto = plainToInstance(moveCopyFilesReq, plain);
  const errors = await validate(dto, { whitelist: true, forbidNonWhitelisted: true });
  return errors.flatMap(e => Object.keys(e.constraints ?? {}).map(k => `${e.property}:${k}`));
}

const good = () => ({
  nCaseid: CASE,
  jFolders: [id(1)],
  jFiles: [id(2), id(3)],
  nToSectionid: SECTION,
  nToBundleid: FOLDER,
  nMasterid: USER,
});

describe('POST bundles-creations/movefiles and /copyfiles — request', () => {
  it('accepts a case, folder and document ids, and a destination (folder optional or null = top of the section)', async () => {
    expect(await errorsOf(good())).toEqual([]);
    const { nToBundleid, ...top } = good();
    expect(await errorsOf(top)).toEqual([]);
    expect(await errorsOf({ ...good(), nToBundleid: null })).toEqual([]);
    expect(await errorsOf({ ...good(), jFolders: [] })).toEqual([]);
  });

  it('refuses a request without a case, lists or a destination section', async () => {
    for (const key of ['nCaseid', 'jFolders', 'jFiles', 'nToSectionid'] as const) {
      const plain: Record<string, unknown> = good();
      delete plain[key];
      expect((await errorsOf(plain)).some(e => e.startsWith(key))).toBe(true);
    }
  });

  it('refuses ids that are not ids, lists given as text, and lists longer than the limit', async () => {
    expect((await errorsOf({ ...good(), jFiles: ['x'] })).some(e => e.startsWith('jFiles'))).toBe(true);
    expect((await errorsOf({ ...good(), jFolders: '{1,2}' })).some(e => e.startsWith('jFolders'))).toBe(true);
    expect((await errorsOf({ ...good(), nToBundleid: 'root' })).some(e => e.startsWith('nToBundleid'))).toBe(true);
    const many = Array.from({ length: MOVE_COPY_MAX + 1 }, (_, i) => id(i));
    expect((await errorsOf({ ...good(), jFiles: many })).some(e => e.startsWith('jFiles'))).toBe(true);
    expect(await errorsOf({ ...good(), jFolders: [], jFiles: many.slice(0, MOVE_COPY_MAX) })).toEqual([]);
  });

  it('refuses the legacy fields (no type, no nSectionid / nBundleid of the old copy / cut)', async () => {
    expect((await errorsOf({ ...good(), type: 'Cut' })).length).toBeGreaterThan(0);
    expect((await errorsOf({ ...good(), nSectionid: SECTION })).length).toBeGreaterThan(0);
  });
});

describe('BundleCreationService.moveFiles / copyFiles', () => {
  let db: { executeRef: jest.Mock; rowQuery: jest.Mock };
  let queue: { add: jest.Mock };
  let log: { error: jest.Mock };
  let service: BundleCreationService;

  const jCopyFiles = [{ nBundledetailid: id(9), cPath: 'doc/c/dc_1.pdf', cToPath: 'doc/c/dc_1_x.pdf', version: 'v1' }];

  beforeEach(() => {
    db = {
      executeRef: jest.fn().mockResolvedValue({ success: true, data: [[{ msg: 1, value: 'Moved', nFolders: 1, nFiles: 2, jMoved: [] }]] }),
      rowQuery: jest.fn().mockResolvedValue({ success: true, data: [] }),
    };
    queue = { add: jest.fn().mockResolvedValue({}) };
    log = { error: jest.fn() };
    service = new BundleCreationService(db as never, {} as never, queue as never, log as never, {} as never);
  });

  const body = () => plainToInstance(moveCopyFilesReq, good());

  it.each(['moveFiles', 'copyFiles'] as const)('%s refuses a user who is neither a super admin nor the admin of this case', async (fn) => {
    await expect(service[fn](body(), false)).rejects.toBeInstanceOf(ForbiddenException);
    expect(db.rowQuery).toHaveBeenCalledWith(expect.stringContaining('"TeamRelation"'), [CASE, USER, expect.any(String)]);
    expect(db.executeRef).not.toHaveBeenCalled();
    const anon = body();
    anon.nMasterid = undefined;
    await expect(service[fn](anon, false)).rejects.toBeInstanceOf(ForbiddenException);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it.each(['moveFiles', 'copyFiles'] as const)('%s refuses nothing picked and the same id twice before the database is asked', async (fn) => {
    const none = body();
    none.jFolders = [];
    none.jFiles = [];
    await expect(service[fn](none, true)).rejects.toBeInstanceOf(BadRequestException);
    const twice = body();
    twice.jFiles = [id(2), id(2).toUpperCase()];
    await expect(service[fn](twice, true)).rejects.toBeInstanceOf(BadRequestException);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('moveFiles lets the admin of the case move, and hands only the known fields to the new procedure', async () => {
    db.rowQuery.mockResolvedValue({ success: true, data: [{ '?column?': 1 }] });
    const res = await service.moveFiles(body(), false);
    expect(res).toEqual({ msg: 1, value: 'Moved', nFolders: 1, nFiles: 2, jMoved: [] });
    expect(db.executeRef).toHaveBeenCalledWith('admin_move_bundles', {
      nMasterid: USER, nCaseid: CASE, nToSectionid: SECTION, nToBundleid: FOLDER, jFolders: [id(1)], jFiles: [id(2), id(3)],
    });
    expect(queue.add).not.toHaveBeenCalled();
  });

  it('moveFiles sends null for the top of a section, and passes on refusals and failures', async () => {
    const b = body();
    b.nToBundleid = undefined;
    db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: -1, value: 'They are already in that folder.' }]] });
    expect(await service.moveFiles(b, true)).toEqual({ msg: -1, value: 'They are already in that folder.' });
    expect(db.executeRef.mock.calls[0][1].nToBundleid).toBeNull();
    db.executeRef.mockResolvedValueOnce({ success: false, error: 'boom' });
    expect(await service.moveFiles(body(), true)).toEqual({ msg: -1, value: 'Failed to move' });
  });

  it('copyFiles saves through the new procedure, queues the stored files, and does not send the file list back', async () => {
    db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: 1, value: 'Copied', nFolders: 0, nFiles: 1, newBDids: [id(9)], newBids: [], jCopyFiles }]] });
    const res = await service.copyFiles(body(), true);
    expect(db.executeRef).toHaveBeenCalledWith('admin_copy_bundles', expect.objectContaining({ nCaseid: CASE, jFiles: [id(2), id(3)] }));
    expect(queue.add).toHaveBeenCalledWith({ jFiles: jCopyFiles }, expect.objectContaining({ attempts: 3 }));
    expect(res).toEqual({ msg: 1, value: 'Copied', nFolders: 0, nFiles: 1, newBDids: [id(9)], newBids: [] });
  });

  it('copyFiles queues nothing when the procedure refuses, or there is no stored file to copy', async () => {
    db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: -1, value: 'The destination already has something of the same name: One.pdf. Rename it first.' }]] });
    expect((await service.copyFiles(body(), true)).msg).toBe(-1);
    db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: 1, value: 'Copied', nFolders: 1, nFiles: 0, jCopyFiles: [] }]] });
    expect((await service.copyFiles(body(), true)).msg).toBe(1);
    db.executeRef.mockResolvedValueOnce({ success: false, error: 'boom' });
    expect(await service.copyFiles(body(), true)).toEqual({ msg: -1, value: 'Failed to copy' });
    expect(queue.add).not.toHaveBeenCalled();
  });

  it('copyFiles says so when the files could not be queued (the copies are saved)', async () => {
    db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: 1, value: 'Copied', nFolders: 0, nFiles: 1, jCopyFiles }]] });
    queue.add.mockRejectedValueOnce(new Error('redis down'));
    const res = await service.copyFiles(body(), true);
    expect(res.msg).toBe(1);
    expect(res.value).toContain('could not be queued');
    expect(log.error).toHaveBeenCalled();
  });
});
