import { readFileSync } from 'fs';
import { join } from 'path';
import { ForbiddenException } from '@nestjs/common';
import { BundleCreationService } from './bundle-creation.service';
import { BundleCreationController } from '../../controllers/bundle/bundle-creation.controller';

/**
 * Security finding V1 / V2 (permission audit 2026-12-08): the four legacy routes deletebundles, copybundles,
 * cutbundles and undobundles ran procedures that act on file and folder ids alone, with no case, owner or role check,
 * so any signed-in account could delete, copy or move the documents of any case. No 3.0 screen calls them (Admin >
 * Case > Documents uses the checked movefiles / copyfiles). Owner's decision 2026-12-08: the four are switched off.
 */
describe('legacy bundle routes are switched off (V1 / V2)', () => {
  const foreign = {
    nCaseid: undefined,
    jFolders: '{11111111-1111-1111-1111-111111111111}',
    jFiles: '{22222222-2222-2222-2222-222222222222}',
    nSectionid: '33333333-3333-3333-3333-333333333333',
    nBundleid: null,
    nMasterid: '44444444-4444-4444-4444-444444444444',
  } as never;

  function makeService() {
    const db = {
      executeRef: jest.fn().mockResolvedValue({ success: true, data: [[{ msg: 1, value: 'Updated', jDelfiles: ['doc/case1/a.pdf'], jCopyFiles: ['doc/case1/a.pdf'] }]] }),
      rowQuery: jest.fn().mockResolvedValue({ success: true, data: [] }),
    };
    const deleteQueue = { add: jest.fn().mockResolvedValue(undefined) };
    const copyQueue = { add: jest.fn().mockResolvedValue(undefined) };
    const utility = { emit: jest.fn() };
    const service = new BundleCreationService(db as never, deleteQueue as never, copyQueue as never, {} as never, utility as never);
    return { service, db, deleteQueue, copyQueue, utility };
  }

  const serviceCalls = ['deleteBundles', 'copyBundles', 'cutBundles', 'undoBundles'] as const;

  it.each(serviceCalls)('service %s refuses and touches neither the database nor the file queues', async (fn) => {
    const { service, db, deleteQueue, copyQueue, utility } = makeService();
    const call = (service[fn] as (body: never) => Promise<unknown>).call(service, foreign);
    await expect(call).rejects.toBeInstanceOf(ForbiddenException);
    await expect(call).rejects.toMatchObject({ response: { msg: -1, value: 'This action is no longer available.' } });
    expect(db.executeRef).not.toHaveBeenCalled();
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(deleteQueue.add).not.toHaveBeenCalled();
    expect(copyQueue.add).not.toHaveBeenCalled();
    expect(utility.emit).not.toHaveBeenCalled();
  });

  it('no code path names the four unchecked procedures any more', () => {
    const source = readFileSync(join(__dirname, 'bundle-creation.service.ts'), 'utf8');
    expect(source).not.toMatch(/['"`](et_)?(delete|copy|cut|undo)_bundles['"`]/);
  });

  it.each(serviceCalls)('controller %s throws the refusal and does not clear the document list cache', async (fn) => {
    const { service, db } = makeService();
    const cache = { updateCache: jest.fn() };
    const controller = new BundleCreationController(service, cache as never);
    await expect((controller[fn] as (body: never) => Promise<unknown>).call(controller, foreign)).rejects.toBeInstanceOf(ForbiddenException);
    expect(db.executeRef).not.toHaveBeenCalled();
    expect(cache.updateCache).not.toHaveBeenCalled();
  });
});
