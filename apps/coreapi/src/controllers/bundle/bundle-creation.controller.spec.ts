import { isolatedSmokeMocker } from '@app/global/testing/isolated-smoke-mocker';
import { Test, TestingModule } from '@nestjs/testing';
import { BundleCreationController } from './bundle-creation.controller';

describe('BundleCreationController', () => {
  let controller: BundleCreationController;

  beforeEach(async () => {
    const module: TestingModule = await Test.createTestingModule({
      controllers: [BundleCreationController],
    }).useMocker(isolatedSmokeMocker).compile();

    controller = module.get<BundleCreationController>(BundleCreationController);
  });

  it('should be defined', () => {
    expect(controller).toBeDefined();
  });
});

describe('BundleCreationController updatetabs (admin bulk tab save)', () => {
  const body = { nCaseid: 'c', nSectionid: 's', jTabs: [{ nBundledetailid: 'd', cTab: 'A' }], nMasterid: 'u' } as never;

  function make(result: unknown) {
    const service = { updateFileTabs: jest.fn().mockResolvedValue(result) };
    const cache = { updateCache: jest.fn() };
    return { controller: new BundleCreationController(service as never, cache as never), service, cache };
  }

  it('passes the super-admin flag the JWT middleware set, and clears the document list cache after a save', async () => {
    const { controller, service, cache } = make({ msg: 1, value: 'Updated', nChanged: 1 });
    await expect(controller.updateFileTabs(body, { isAdmin: true } as never)).resolves.toEqual({ msg: 1, value: 'Updated', nChanged: 1 });
    expect(service.updateFileTabs).toHaveBeenCalledWith(body, true);
    expect(cache.updateCache).toHaveBeenCalledWith(body, ['bundledetail']);
  });

  it('treats a request without the flag as not a super admin, and leaves the cache when nothing was saved', async () => {
    const { controller, service, cache } = make({ msg: -1, value: 'refused' });
    await controller.updateFileTabs(body, {} as never);
    expect(service.updateFileTabs).toHaveBeenCalledWith(body, false);
    expect(cache.updateCache).not.toHaveBeenCalled();
  });
});

describe('BundleCreationController movefiles / copyfiles (Admin > Case > Documents)', () => {
  const body = { nCaseid: 'c', jFolders: [], jFiles: ['d'], nToSectionid: 's', nMasterid: 'u' } as never;

  function make(result: unknown) {
    const service = { moveFiles: jest.fn().mockResolvedValue(result), copyFiles: jest.fn().mockResolvedValue(result) };
    const cache = { updateCache: jest.fn() };
    return { controller: new BundleCreationController(service as never, cache as never), service, cache };
  }

  it.each(['moveFiles', 'copyFiles'] as const)('%s passes the super-admin flag and clears the document list cache after a change', async (fn) => {
    const { controller, service, cache } = make({ msg: 1, value: 'done' });
    await expect(controller[fn](body, { isAdmin: true } as never)).resolves.toEqual({ msg: 1, value: 'done' });
    expect(service[fn]).toHaveBeenCalledWith(body, true);
    expect(cache.updateCache).toHaveBeenCalledWith(body, ['bundledetail']);
  });

  it.each(['moveFiles', 'copyFiles'] as const)('%s treats a request without the flag as not a super admin, and keeps the cache after a refusal', async (fn) => {
    const { controller, service, cache } = make({ msg: -1, value: 'refused' });
    await controller[fn](body, {} as never);
    expect(service[fn]).toHaveBeenCalledWith(body, false);
    expect(cache.updateCache).not.toHaveBeenCalled();
  });
});

describe('BundleCreationController updatedetails (Admin > Case > Documents "Edit columns")', () => {
  const body = { nCaseid: 'c', nSectionid: 's', jFiles: [{ nBundledetailid: 'd', cTab: 'A' }], jFolders: [], nMasterid: 'u' } as never;

  function make(result: unknown) {
    const service = { updateFileDetails: jest.fn().mockResolvedValue(result) };
    const cache = { updateCache: jest.fn() };
    return { controller: new BundleCreationController(service as never, cache as never), service, cache };
  }

  it('passes the super-admin flag and clears the document list cache after a save', async () => {
    const { controller, service, cache } = make({ msg: 1, value: 'Updated', nChanged: 1 });
    await expect(controller.updateFileDetails(body, { isAdmin: true } as never)).resolves.toEqual({ msg: 1, value: 'Updated', nChanged: 1 });
    expect(service.updateFileDetails).toHaveBeenCalledWith(body, true);
    expect(cache.updateCache).toHaveBeenCalledWith(body, ['bundledetail']);
  });

  it('treats a request without the flag as not a super admin, and leaves the cache when nothing was saved', async () => {
    const { controller, service, cache } = make({ msg: -1, value: 'refused' });
    await controller.updateFileDetails(body, {} as never);
    expect(service.updateFileDetails).toHaveBeenCalledWith(body, false);
    expect(cache.updateCache).not.toHaveBeenCalled();
  });
});
