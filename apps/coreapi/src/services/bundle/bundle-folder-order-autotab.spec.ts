import { BadRequestException, ForbiddenException } from '@nestjs/common';
import { plainToInstance } from 'class-transformer';
import { validate } from 'class-validator';

import {
  autotabApplyReq, autotabPreviewReq, autotabStartReq, autotabUndoReq, folderOrderReq, folderOrderSaveReq, FOLDER_ORDER_MAX,
} from '../../interfaces/bundle.management';
import { BundleCreationService } from './bundle-creation.service';

/**
 * Admin > Case > Documents "Arrange sub-folders" and "Number tabs below this folder" (plan
 * qa-reports/tab-reference-assign-2026-12-14/PLAN.md, phase 2): six routes on the procedures of migration
 * dev_etabella_tech_uuid_2026-12-14_folder_order_autotab.sql, which check everything again.
 */
const CASE = '6c3da821-9d87-4d9b-95c3-1c6e870d07fb';
const SECTION = '1e9becd0-c419-4fba-a0b6-cd0b438c8cbd';
const FOLDER = '2f0c7a51-7d3e-4c41-9a43-5b9e0c1d2e3f';
const RUN = '9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d';
const USER = '7c987b4c-8228-4254-b6ed-d265be6ffa23';
const FINGERPRINT = '0123456789abcdef0123456789abcdef';
const id = (n: number) => `00000000-0000-4000-8000-${String(n).padStart(12, '0')}`;

/** What the ValidationPipe of coreapi does (whitelist + forbidNonWhitelisted). */
async function errorsOf(cls: new () => object, plain: Record<string, unknown>): Promise<string[]> {
  const errors = await validate(plainToInstance(cls, plain), { whitelist: true, forbidNonWhitelisted: true });
  return errors.flatMap(e => Object.keys(e.constraints ?? {}).map(k => `${e.property}:${k}`));
}
const refuses = async (cls: new () => object, plain: Record<string, unknown>, field: string) =>
  expect((await errorsOf(cls, plain)).some(e => e.startsWith(`${field}:`))).toBe(true);

const orderGood = () => ({ nCaseid: CASE, nSectionid: SECTION, nParentBundleid: FOLDER, nMasterid: USER });
const saveGood = () => ({ ...orderGood(), jOrder: [id(2), id(1), id(3)] });
const previewGood = () => ({ nCaseid: CASE, nSectionid: SECTION, nBundleid: FOLDER, nMasterid: USER });
const applyGood = () => ({ ...previewGood(), cFingerprint: FINGERPRINT });
const undoGood = () => ({ nCaseid: CASE, nRunid: RUN, nMasterid: USER });
const startGood = () => ({ nCaseid: CASE, nSectionid: SECTION, nBundleid: FOLDER, nMasterid: USER });

describe('folder order requests (GET folderorder, POST folderorder/reset, POST folderorder)', () => {
  it('accepts one folder of a section, or the top of the section when no parent folder is named', async () => {
    expect(await errorsOf(folderOrderReq, orderGood())).toEqual([]);
    const top: Record<string, unknown> = orderGood();
    delete top['nParentBundleid'];
    expect(await errorsOf(folderOrderReq, top)).toEqual([]);
  });

  it('refuses a request without a case or a section, ids that are not ids and any other field', async () => {
    for (const key of ['nCaseid', 'nSectionid'] as const) {
      const plain: Record<string, unknown> = orderGood();
      delete plain[key];
      await refuses(folderOrderReq, plain, key);
    }
    await refuses(folderOrderReq, { ...orderGood(), nParentBundleid: 'x' }, 'nParentBundleid');
    await refuses(folderOrderReq, { ...orderGood(), nSectionid: '' }, 'nSectionid');
    await refuses(folderOrderReq, { ...orderGood(), jOrder: [id(1)] }, 'jOrder');
  });

  it('a save names the sub-folders in their new order: at least one, ids only, at most FOLDER_ORDER_MAX', async () => {
    expect(await errorsOf(folderOrderSaveReq, saveGood())).toEqual([]);
    await refuses(folderOrderSaveReq, { ...saveGood(), jOrder: [] }, 'jOrder');
    await refuses(folderOrderSaveReq, { ...saveGood(), jOrder: [id(1), 'x'] }, 'jOrder');
    await refuses(folderOrderSaveReq, { ...saveGood(), jOrder: 'x' }, 'jOrder');
    await refuses(folderOrderSaveReq, { ...saveGood(), jOrder: Array.from({ length: FOLDER_ORDER_MAX + 1 }, (_, i) => id(i)) }, 'jOrder');
    const none: Record<string, unknown> = saveGood();
    delete none['jOrder'];
    await refuses(folderOrderSaveReq, none, 'jOrder');
  });
});

describe('number tabs requests (POST autotab/preview, autotab/apply, autotab/undo)', () => {
  it('a preview needs the case, the section and the folder; every option is optional', async () => {
    expect(await errorsOf(autotabPreviewReq, previewGood())).toEqual([]);
    expect(await errorsOf(autotabPreviewReq, {
      ...previewGood(), cStart: 'A11.2', cSeparator: 'dot', cCover: 'one', cFiles: 'after', cScope: 'blank', bFolderRefs: false,
    })).toEqual([]);
    expect(await errorsOf(autotabPreviewReq, { ...previewGood(), cStart: '' })).toEqual([]);
    for (const key of ['nCaseid', 'nSectionid', 'nBundleid'] as const) {
      const plain: Record<string, unknown> = previewGood();
      delete plain[key];
      await refuses(autotabPreviewReq, plain, key);
    }
  });

  it('refuses an option the procedure does not know, a start reference longer than a tab and any other field', async () => {
    await refuses(autotabPreviewReq, { ...previewGood(), cSeparator: '-' }, 'cSeparator');
    await refuses(autotabPreviewReq, { ...previewGood(), cCover: 'two' }, 'cCover');
    await refuses(autotabPreviewReq, { ...previewGood(), cFiles: 'middle' }, 'cFiles');
    await refuses(autotabPreviewReq, { ...previewGood(), cScope: 'some' }, 'cScope');
    await refuses(autotabPreviewReq, { ...previewGood(), bFolderRefs: 'yes' }, 'bFolderRefs');
    await refuses(autotabPreviewReq, { ...previewGood(), cStart: 'x'.repeat(51) }, 'cStart');
    await refuses(autotabPreviewReq, { ...previewGood(), cStart: 7 }, 'cStart');
    await refuses(autotabPreviewReq, { ...previewGood(), cFingerprint: FINGERPRINT }, 'cFingerprint');
    await refuses(autotabPreviewReq, { ...previewGood(), cTab: 'A1' }, 'cTab');
  });

  it('the numbering style is one counter or by level (2026-12-14); any other is refused', async () => {
    expect(await errorsOf(autotabPreviewReq, { ...previewGood(), cStyle: 'counter' })).toEqual([]);
    expect(await errorsOf(autotabPreviewReq, { ...previewGood(), cStyle: 'level' })).toEqual([]);
    expect(await errorsOf(autotabApplyReq, { ...applyGood(), cStyle: 'level' })).toEqual([]);
    await refuses(autotabPreviewReq, { ...previewGood(), cStyle: 'tree' }, 'cStyle');
    await refuses(autotabPreviewReq, { ...previewGood(), cStyle: '' }, 'cStyle');
    await refuses(autotabPreviewReq, { ...previewGood(), cStyle: 3 }, 'cStyle');
    await refuses(autotabApplyReq, { ...applyGood(), cStyle: 'LEVEL' }, 'cStyle');
  });

  it("by level, every level or top level only (2026-12-14); any other is refused (the procedure refuses 'top' by one counter)", async () => {
    expect(await errorsOf(autotabPreviewReq, { ...previewGood(), cStyle: 'level', cLevels: 'all' })).toEqual([]);
    expect(await errorsOf(autotabPreviewReq, { ...previewGood(), cStyle: 'level', cLevels: 'top' })).toEqual([]);
    expect(await errorsOf(autotabApplyReq, { ...applyGood(), cStyle: 'level', cLevels: 'top' })).toEqual([]);
    await refuses(autotabPreviewReq, { ...previewGood(), cStyle: 'level', cLevels: 'first' }, 'cLevels');
    await refuses(autotabPreviewReq, { ...previewGood(), cStyle: 'level', cLevels: '' }, 'cLevels');
    await refuses(autotabPreviewReq, { ...previewGood(), cStyle: 'level', cLevels: 1 }, 'cLevels');
    await refuses(autotabApplyReq, { ...applyGood(), cStyle: 'level', cLevels: 'TOP' }, 'cLevels');
  });

  it('an apply is the preview request with the fingerprint the preview gave (32 hex digits)', async () => {
    expect(await errorsOf(autotabApplyReq, applyGood())).toEqual([]);
    expect(await errorsOf(autotabApplyReq, { ...applyGood(), cScope: 'blank', cSource: 'Number tabs' })).toEqual([]);
    const none: Record<string, unknown> = applyGood();
    delete none['cFingerprint'];
    await refuses(autotabApplyReq, none, 'cFingerprint');
    await refuses(autotabApplyReq, { ...applyGood(), cFingerprint: 'not a fingerprint' }, 'cFingerprint');
    await refuses(autotabApplyReq, { ...applyGood(), cSource: 'x'.repeat(201) }, 'cSource');
    await refuses(autotabApplyReq, { ...applyGood(), cSeparator: '-' }, 'cSeparator');
  });

  it('an undo names the case and the run, nothing else', async () => {
    expect(await errorsOf(autotabUndoReq, undoGood())).toEqual([]);
    await refuses(autotabUndoReq, { ...undoGood(), nRunid: 'x' }, 'nRunid');
    const none: Record<string, unknown> = undoGood();
    delete none['nRunid'];
    await refuses(autotabUndoReq, none, 'nRunid');
    await refuses(autotabUndoReq, { ...undoGood(), nSectionid: SECTION }, 'nSectionid');
  });

  it('the start of a folder (POST autotab/start, R2 2026-12-14) names the case, the section and the folder, nothing else', async () => {
    expect(await errorsOf(autotabStartReq, startGood())).toEqual([]);
    for (const f of ['nCaseid', 'nSectionid', 'nBundleid']) {
      const none: Record<string, unknown> = startGood();
      delete none[f];
      await refuses(autotabStartReq, none, f);
      await refuses(autotabStartReq, { ...startGood(), [f]: 'x' }, f);
    }
    await refuses(autotabStartReq, { ...startGood(), cStart: 'DA2' }, 'cStart');
  });
});

describe('BundleCreationService: folder order and number tabs', () => {
  let db: { executeRef: jest.Mock; rowQuery: jest.Mock };
  let service: BundleCreationService;
  const answer = { msg: 1, value: 'OK' };

  beforeEach(() => {
    db = {
      executeRef: jest.fn().mockResolvedValue({ success: true, data: [[answer]] }),
      rowQuery: jest.fn().mockResolvedValue({ success: true, data: [] }),
    };
    service = new BundleCreationService(db as never, {} as never, {} as never, {} as never, {} as never);
  });

  /** Each route: how the service is called, the procedure it calls, and what it says when the call fails. */
  const routes: [string, (admin: boolean) => Promise<unknown>, string, string][] = [
    ['folderOrder', a => service.folderOrder(plainToInstance(folderOrderReq, orderGood()), a), 'admin_folder_order_get', 'Failed to read the folder order'],
    ['saveFolderOrder', a => service.saveFolderOrder(plainToInstance(folderOrderSaveReq, saveGood()), a), 'admin_folder_order_save', 'Failed to save the folder order'],
    ['resetFolderOrder', a => service.resetFolderOrder(plainToInstance(folderOrderReq, orderGood()), a), 'admin_folder_order_reset', 'Failed to reset the folder order'],
    ['autotabPreview', a => service.autotabPreview(plainToInstance(autotabPreviewReq, previewGood()), a), 'admin_autotab_preview', 'Failed to prepare the numbering'],
    ['autotabApply', a => service.autotabApply(plainToInstance(autotabApplyReq, applyGood()), a), 'admin_autotab_apply', 'Failed to save the tabs'],
    ['autotabUndo', a => service.autotabUndo(plainToInstance(autotabUndoReq, undoGood()), a), 'admin_autotab_undo', 'Failed to undo the numbering'],
    ['autotabStart', a => service.autotabStart(plainToInstance(autotabStartReq, startGood()), a), 'admin_autotab_start', 'Failed to read the start'],
  ];

  it.each(routes)('%s refuses a user who is neither a super admin nor an admin of this case', async (_n, call) => {
    await expect(call(false)).rejects.toBeInstanceOf(ForbiddenException);
    expect(db.rowQuery).toHaveBeenCalledWith(expect.stringContaining('"TeamRelation"'), [CASE, USER, expect.any(String)]);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it.each(routes)('%s lets an admin of the case through, and a super admin without asking', async (_n, call, key) => {
    db.rowQuery.mockResolvedValue({ success: true, data: [{ '?column?': 1 }] });
    expect(await call(false)).toEqual(answer);
    expect(db.executeRef).toHaveBeenLastCalledWith(key, expect.objectContaining({ nCaseid: CASE, nMasterid: USER }));
    db.rowQuery.mockClear();
    expect(await call(true)).toEqual(answer);
    expect(db.rowQuery).not.toHaveBeenCalled();
  });

  it.each(routes)('%s passes on the reason when the procedure refuses, and says so when the call fails', async (_n, call, _k, failed) => {
    db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: -1, value: 'Case Admin rights required.' }]] });
    expect(await call(true)).toEqual({ msg: -1, value: 'Case Admin rights required.' });
    db.executeRef.mockResolvedValueOnce({ success: false, error: 'boom' });
    expect(await call(true)).toEqual({ msg: -1, value: failed });
    db.executeRef.mockResolvedValueOnce({ success: true, data: [[]] });
    expect(await call(true)).toEqual({ msg: -1, value: failed });
  });

  it('the start call hands the procedure exactly the case, the section, the folder and the user', async () => {
    await service.autotabStart(plainToInstance(autotabStartReq, startGood()), true);
    expect(db.executeRef).toHaveBeenLastCalledWith('admin_autotab_start',
      { nCaseid: CASE, nSectionid: SECTION, nBundleid: FOLDER, nMasterid: USER });
  });

  it('folder order calls name the folder, or null for the top of the section', async () => {
    await service.folderOrder(plainToInstance(folderOrderReq, orderGood()), true);
    expect(db.executeRef).toHaveBeenLastCalledWith('admin_folder_order_get',
      { nCaseid: CASE, nSectionid: SECTION, nParentBundleid: FOLDER, nMasterid: USER });
    const top: Record<string, unknown> = orderGood();
    delete top['nParentBundleid'];
    await service.resetFolderOrder(plainToInstance(folderOrderReq, top), true);
    expect(db.executeRef).toHaveBeenLastCalledWith('admin_folder_order_reset',
      { nCaseid: CASE, nSectionid: SECTION, nParentBundleid: null, nMasterid: USER });
  });

  it('a save hands the procedure the new order as sent', async () => {
    await service.saveFolderOrder(plainToInstance(folderOrderSaveReq, saveGood()), true);
    expect(db.executeRef).toHaveBeenLastCalledWith('admin_folder_order_save',
      { nCaseid: CASE, nSectionid: SECTION, nParentBundleid: FOLDER, nMasterid: USER, jOrder: [id(2), id(1), id(3)] });
  });

  it('a save that names a folder twice is refused before the database is asked', async () => {
    const twice = plainToInstance(folderOrderSaveReq, { ...saveGood(), jOrder: [id(1), id(2), id(1).toUpperCase()] });
    await expect(service.saveFolderOrder(twice, true)).rejects.toBeInstanceOf(BadRequestException);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('a preview sends only the options given, so the procedure applies its own defaults to the rest', async () => {
    await service.autotabPreview(plainToInstance(autotabPreviewReq, previewGood()), true);
    expect(db.executeRef).toHaveBeenLastCalledWith('admin_autotab_preview',
      { nCaseid: CASE, nSectionid: SECTION, nBundleid: FOLDER, nMasterid: USER });
    await service.autotabPreview(plainToInstance(autotabPreviewReq, {
      ...previewGood(), cStart: 'A11.2', cSeparator: 'dot', cCover: 'one', cFiles: 'after', cScope: 'blank', bFolderRefs: false,
    }), true);
    expect(db.executeRef).toHaveBeenLastCalledWith('admin_autotab_preview', {
      nCaseid: CASE, nSectionid: SECTION, nBundleid: FOLDER, nMasterid: USER,
      cStart: 'A11.2', cSeparator: 'dot', cCover: 'one', cFiles: 'after', cScope: 'blank', bFolderRefs: false,
    });
  });

  it('by level, a preview and an apply send the style; left out, it is not sent (one counter)', async () => {
    await service.autotabPreview(plainToInstance(autotabPreviewReq, { ...previewGood(), cStyle: 'level', cCover: 'one' }), true);
    expect(db.executeRef).toHaveBeenLastCalledWith('admin_autotab_preview',
      { nCaseid: CASE, nSectionid: SECTION, nBundleid: FOLDER, nMasterid: USER, cCover: 'one', cStyle: 'level' });
    await service.autotabApply(plainToInstance(autotabApplyReq, { ...applyGood(), cStyle: 'level' }), true);
    expect(db.executeRef).toHaveBeenLastCalledWith('admin_autotab_apply', expect.objectContaining({ cStyle: 'level', cFingerprint: FINGERPRINT }));
    await service.autotabPreview(plainToInstance(autotabPreviewReq, previewGood()), true);
    expect(db.executeRef.mock.calls.at(-1)?.[1]).not.toHaveProperty('cStyle');
  });

  it('top level only is sent with the style, to the preview and the apply; left out, it is not sent', async () => {
    await service.autotabPreview(plainToInstance(autotabPreviewReq, { ...previewGood(), cStyle: 'level', cLevels: 'top' }), true);
    expect(db.executeRef).toHaveBeenLastCalledWith('admin_autotab_preview',
      { nCaseid: CASE, nSectionid: SECTION, nBundleid: FOLDER, nMasterid: USER, cStyle: 'level', cLevels: 'top' });
    await service.autotabApply(plainToInstance(autotabApplyReq, { ...applyGood(), cStyle: 'level', cLevels: 'top' }), true);
    expect(db.executeRef).toHaveBeenLastCalledWith('admin_autotab_apply',
      expect.objectContaining({ cStyle: 'level', cLevels: 'top', cFingerprint: FINGERPRINT }));
    await service.autotabPreview(plainToInstance(autotabPreviewReq, { ...previewGood(), cStyle: 'level' }), true);
    expect(db.executeRef.mock.calls.at(-1)?.[1]).not.toHaveProperty('cLevels');
  });

  it('an apply sends the same request as its preview, the fingerprint and where it came from', async () => {
    await service.autotabApply(plainToInstance(autotabApplyReq, { ...applyGood(), cScope: 'blank' }), true);
    expect(db.executeRef).toHaveBeenLastCalledWith('admin_autotab_apply', {
      nCaseid: CASE, nSectionid: SECTION, nBundleid: FOLDER, nMasterid: USER, cScope: 'blank',
      cFingerprint: FINGERPRINT, cSource: null,
    });
    await service.autotabApply(plainToInstance(autotabApplyReq, { ...applyGood(), cSource: 'Number tabs (A11.2)' }), true);
    expect(db.executeRef).toHaveBeenLastCalledWith('admin_autotab_apply', expect.objectContaining({ cSource: 'Number tabs (A11.2)' }));
  });

  it('an undo sends the case and the run (the procedure checks the run is in that case)', async () => {
    await service.autotabUndo(plainToInstance(autotabUndoReq, undoGood()), true);
    expect(db.executeRef).toHaveBeenLastCalledWith('admin_autotab_undo', { nCaseid: CASE, nRunid: RUN, nMasterid: USER });
  });

  it('passes on the whole answer of a preview: counts, clashes, rows and fingerprint', async () => {
    const preview = {
      msg: 1, value: 'OK', cStart: 'A11.2', cSeparator: '.', nFiles: 2, nFilesChanged: 1, nClashes: 1,
      jClashes: [{ nId: id(1), cNew: 'A11.2.1', nOtherid: id(9) }], jFiles: [{ nId: id(1) }], jFolders: [], cFingerprint: FINGERPRINT,
    };
    db.executeRef.mockResolvedValueOnce({ success: true, data: [[preview]] });
    expect(await service.autotabPreview(plainToInstance(autotabPreviewReq, previewGood()), true)).toEqual(preview);
  });
});
