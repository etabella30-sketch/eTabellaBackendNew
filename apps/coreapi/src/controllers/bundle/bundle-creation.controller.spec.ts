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
