import { plainToInstance } from 'class-transformer';
import { validate } from 'class-validator';

import { QueryBuilderService } from '@app/global/db/pg/query-builder.service';

import { updateBundleReq } from '../../interfaces/bundle.management';
import { BundleCreationService } from './bundle-creation.service';

/**
 * POST bundles-creations/updatetag: the reference of one folder (Admin > Case > Documents "Folder reference").
 * Owner 2026-12-14: a user can take a folder reference away (leave it blank). et_admin_update_bundle_tag saves what it
 * is given, and the query builder turns a null text value (c…) into '', so a blank reference is left out of the request:
 * the procedure then reads null and the folder has no reference (never an empty one). "Auto" numbers every folder and
 * file below from the reference, so it needs one.
 */
const FOLDER = '2f0c7a51-7d3e-4c41-9a43-5b9e0c1d2e3f';
const USER = '7c987b4c-8228-4254-b6ed-d265be6ffa23';

/** What the ValidationPipe of coreapi does (whitelist + forbidNonWhitelisted). */
async function errorsOf(plain: Record<string, unknown>): Promise<string[]> {
  const errors = await validate(plainToInstance(updateBundleReq, plain), { whitelist: true, forbidNonWhitelisted: true });
  return errors.flatMap(e => Object.keys(e.constraints ?? {}).map(k => `${e.property}:${k}`));
}
const good = (extra: Record<string, unknown> = {}) => ({ nBundleid: FOLDER, cBundletag: 'A2', bisAutoassign: false, nMasterid: USER, ...extra });

describe('folder reference request (POST updatetag)', () => {
  it('takes a reference, and a blank one (the reference is taken away)', async () => {
    expect(await errorsOf(good())).toEqual([]);
    expect(await errorsOf(good({ cBundletag: '' }))).toEqual([]);
    expect(await errorsOf(good({ cBundletag: '   ' }))).toEqual([]);
  });

  it('still needs the reference field, as text', async () => {
    const plain: Record<string, unknown> = good();
    delete plain['cBundletag'];
    expect((await errorsOf(plain)).some(e => e.startsWith('cBundletag:'))).toBe(true);
    expect((await errorsOf(good({ cBundletag: 7 }))).some(e => e.startsWith('cBundletag:'))).toBe(true);
    expect((await errorsOf(good({ cBundletag: null }))).some(e => e.startsWith('cBundletag:'))).toBe(true);
  });
});

describe('BundleCreationService.updateBundleTag', () => {
  let db: { executeRef: jest.Mock };
  let service: BundleCreationService;

  beforeEach(() => {
    db = { executeRef: jest.fn().mockResolvedValue({ success: true, data: [[{ msg: 1, value: 'Updated' }]] }) };
    service = new BundleCreationService(db as never, {} as never, {} as never, {} as never, {} as never);
  });

  it('sends a reference exactly as given (as before)', async () => {
    expect(await service.updateBundleTag(plainToInstance(updateBundleReq, good({ cBundletag: 'A2' })))).toEqual({ msg: 1, value: 'Updated' });
    expect(db.executeRef).toHaveBeenLastCalledWith('admin_update_bundle_tag', expect.objectContaining({ nBundleid: FOLDER, cBundletag: 'A2' }));
  });

  it('a blank reference is left out of the request: the procedure reads null, the folder has no reference (not an empty one)', async () => {
    for (const blank of ['', '   ']) {
      expect(await service.updateBundleTag(plainToInstance(updateBundleReq, good({ cBundletag: blank })))).toEqual({ msg: 1, value: 'Updated' });
      const [fn, params] = db.executeRef.mock.calls.at(-1)!;
      expect(fn).toBe('admin_update_bundle_tag');
      expect(params).toMatchObject({ nBundleid: FOLDER, bisAutoassign: false });
      expect(params).not.toHaveProperty('cBundletag');
      // what really reaches the database: the query builder would have made a null (or '') an empty string
      const sql = new QueryBuilderService().buildQuery({ ...params }, fn, 1);
      expect(sql).toContain(`"nBundleid":"${FOLDER}"`);
      expect(sql).not.toContain('cBundletag');
    }
  });

  it('a reference reaches the database as given', async () => {
    await service.updateBundleTag(plainToInstance(updateBundleReq, good({ cBundletag: 'A2' })));
    const [fn, params] = db.executeRef.mock.calls.at(-1)!;
    expect(new QueryBuilderService().buildQuery({ ...params }, fn, 1)).toContain('"cBundletag":"A2"');
  });

  it('auto with a blank reference is refused before the database: it would number everything below from nothing', async () => {
    expect(await service.updateBundleTag(plainToInstance(updateBundleReq, good({ cBundletag: ' ', bisAutoassign: true }))))
      .toEqual({ msg: -1, value: 'Give the reference to number from.' });
    expect(db.executeRef).not.toHaveBeenCalled();
  });
});
