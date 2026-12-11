import { BadRequestException } from '@nestjs/common';
import { DomainError } from '@app/api-kernel';
import { DocumentsService } from '@app/rt-features/documents/documents.service';
import { MarkNavigatorService } from '@app/rt-features/marknav/marknav.service';
import { BundleCreationService } from './bundle/bundle-creation.service';
import { MarknavService } from './marknav/marknav.service';
import { NavigationService } from './navigation/navigation.service';
import { SidenavService } from './sidenav/sidenav.service';
import { WorkspaceService } from './workspace/workspace.service';
import { MarknavService as RealtimeMarknavService } from '../../../realtime-server/src/services/marknav/marknav.service';

/**
 * Security finding V3 (permission audit 2026-12-08): the list procedures build SQL from request text. Every service
 * that calls one must refuse an unsafe request BEFORE the procedure runs, and must still pass an ordinary one on.
 */
describe('list requests are checked before their procedure runs (V3)', () => {
  const CASE = 'b111023e-078c-47f4-bbf8-3a07ae037e10';
  const badFilter = JSON.stringify([{ name: 'CLAIM', type: 'C', value: 'OR true OR' }]);
  const goodFilter = JSON.stringify([{ name: 'CLAIM', type: 'V', value: [CASE] }]);
  const refusal = { response: { msg: -1, value: 'This request is not valid.' } };

  const makeDb = () => ({
    executeRef: jest.fn().mockResolvedValue({ success: true, data: [[]] }),
    rowQuery: jest.fn().mockResolvedValue({ success: true, data: [] }),
  });

  type Call = readonly [name: string, run: (db: ReturnType<typeof makeDb>, query: Record<string, unknown>) => Promise<unknown>];

  const filtered: readonly Call[] = [
    ['navigation getFactlist', (db, q) => new NavigationService(db as never, {} as never).getFactlist(q as never)],
    ['navigation getFactByCompany', (db, q) => new NavigationService(db as never, {} as never).getFactByCompany(q as never)],
    ['navigation getFactlinks', (db, q) => new NavigationService(db as never, {} as never).getFactlinks(q as never)],
    ['navigation getDoclinks', (db, q) => new NavigationService(db as never, {} as never).getDoclinks(q as never)],
    ['navigation getWebLinks', (db, q) => new NavigationService(db as never, {} as never).getWebLinks(q as never)],
    ['navigation getAll', (db, q) => new NavigationService(db as never, {} as never).getAll(q as never)],
    ['navigation getAllLinks', (db, q) => new NavigationService(db as never, {} as never).getAllLinks(q as never)],
    ['marknav getFactlist', (db, q) => new MarknavService(db as never).getFactlist(q as never)],
    ['marknav getFactByCompany', (db, q) => new MarknavService(db as never).getFactByCompany(q as never)],
    ['marknav getFactlinks', (db, q) => new MarknavService(db as never).getFactlinks(q as never)],
    ['realtime marknav getFactlist', (db, q) => new RealtimeMarknavService(db as never).getFactlist(q as never)],
    ['realtime marknav getFactByCompany', (db, q) => new RealtimeMarknavService(db as never).getFactByCompany(q as never)],
    ['workspace getDataByFunction (fact list)', (db, q) => new WorkspaceService(db as never).getDataByFunction(q as never, 'workspace_fact_files')],
    ['workspace getIssueContactByFunction', (db, q) => new WorkspaceService(db as never).getIssueContactByFunction(q as never, 'workspace_issues_list')],
    ['sidenav getDataByFunction', (db, q) => new SidenavService(db as never).getDataByFunction(q as never, 'sidenave_tasks_filetasks')],
    ['sidenav getFileContactByFunction', (db, q) => new SidenavService(db as never).getFileContactByFunction(q as never, 'sidenav_filecontacts_list')],
    ['bundles getSearchedBundles', (db, q) => new BundleCreationService(db as never, {} as never, {} as never, {} as never, {} as never).getSearchedBundles(q as never)],
    ['bundles getBundleTypes', (db, q) => new BundleCreationService(db as never, {} as never, {} as never, {} as never, {} as never).getBundleTypes(q as never)],
  ];

  it.each(filtered)('%s refuses an unsafe filter and does not call the database', async (_name, run) => {
    const db = makeDb();
    const call = run(db, { nCaseid: CASE, nMasterid: CASE, jFilter: badFilter });
    await expect(call).rejects.toBeInstanceOf(BadRequestException);
    await expect(call).rejects.toMatchObject(refusal);
    expect(db.executeRef).not.toHaveBeenCalled();
    expect(db.rowQuery).not.toHaveBeenCalled();
  });

  it.each(filtered)('%s still passes an ordinary request on to its procedure', async (_name, run) => {
    const db = makeDb();
    await run(db, { nCaseid: CASE, nMasterid: CASE, jFilter: goodFilter });
    expect(db.executeRef).toHaveBeenCalledTimes(1);
    expect(db.executeRef.mock.calls[0][1]).toMatchObject({ jFilter: goodFilter });
  });

  it.each([
    ['navigation getFactlist', (db: ReturnType<typeof makeDb>, q: Record<string, unknown>) => new NavigationService(db as never, {} as never).getFactlist(q as never)],
    ['marknav getFactlist', (db: ReturnType<typeof makeDb>, q: Record<string, unknown>) => new MarknavService(db as never).getFactlist(q as never)],
    ['realtime marknav getFactlist', (db: ReturnType<typeof makeDb>, q: Record<string, unknown>) => new RealtimeMarknavService(db as never).getFactlist(q as never)],
  ] as const)('%s refuses a fact type that could leave its quotes', async (_name, run) => {
    const db = makeDb();
    await expect(run(db, { nBundledetailid: CASE, cFType: "QF' or 'a'='a" })).rejects.toMatchObject(refusal);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('sidenav file contacts refuses search text with a quote, passes ordinary text', async () => {
    const db = makeDb();
    const service = new SidenavService(db as never);
    await expect(service.getFileContactByFunction({ nCaseid: CASE, cSearch: "x%' or true --" } as never, 'sidenav_filecontacts_list')).rejects.toMatchObject(refusal);
    expect(db.executeRef).not.toHaveBeenCalled();
    await service.getFileContactByFunction({ nCaseid: CASE, cSearch: 'Anna Smith' } as never, 'sidenav_filecontacts_list');
    expect(db.executeRef).toHaveBeenCalledTimes(1);
  });

  it('document search refuses an unsafe contentType, and lets search text inside the filter hold a quote', async () => {
    const db = makeDb();
    const service = new BundleCreationService(db as never, {} as never, {} as never, {} as never, {} as never);
    await expect(service.getSearchedBundles({ nCaseid: CASE, contentType: 'cTab", (select 1), "x' } as never)).rejects.toMatchObject(refusal);
    await expect(service.getBundleTypes({ nCaseid: CASE, jFilter: JSON.stringify({ cMatchCase: "C' or true --" }) } as never)).rejects.toMatchObject(refusal);
    expect(db.executeRef).not.toHaveBeenCalled();
    await service.getSearchedBundles({ nCaseid: CASE, contentType: 'All', jFilter: JSON.stringify({ cSearch: "O'Brien", cMatchCase: 'C' }) } as never);
    expect(db.executeRef).toHaveBeenCalledTimes(1);
  });

  describe('shared libraries (both hosts)', () => {
    const caller = { userId: CASE } as never;
    const makeSp = () => ({ call: jest.fn().mockResolvedValue({ ok: true, cursors: [[], [], []] }) });

    it.each([
      ['cSorttype', 'ASC,(select 1)'],
      ['cSortby', "cTab' WHEN 'x' THEN (select 1) END --"],
      ['cFiletype', "'||(select version())||'"],
      ['contentType', 'cTab", (select 1), "x'],
      ['jFilter', badFilter],
    ])('documents bundleDetail and bundleDetailSearch refuse %s = %s', async (field, value) => {
      const sp = makeSp();
      const service = new DocumentsService(sp as never);
      for (const call of [service.bundleDetail(caller, { nSectionid: CASE, [field]: value } as never), service.bundleDetailSearch(caller, { nSectionid: CASE, [field]: value } as never)]) {
        await expect(call).rejects.toBeInstanceOf(DomainError);
        await expect(call).rejects.toMatchObject({ code: 'invalid', message: 'This request is not valid.' });
      }
      expect(sp.call).not.toHaveBeenCalled();
    });

    it('documents bundleDetail passes an ordinary request on', async () => {
      const sp = makeSp();
      await new DocumentsService(sp as never).bundleDetail(caller, { nSectionid: CASE, cSortby: 'cTab', cSorttype: 'ASC', cFiletype: 'ALL', cSearch: "O'Brien" } as never);
      expect(sp.call).toHaveBeenCalledTimes(1);
    });

    it('mark navigator all refuses an unsafe filter, passes an ordinary one on', async () => {
      const sp = makeSp();
      const service = new MarkNavigatorService(sp as never);
      const call = service.all(caller, { nBundledetailid: CASE, jFilter: badFilter } as never);
      await expect(call).rejects.toMatchObject({ code: 'invalid', message: 'This request is not valid.' });
      expect(sp.call).not.toHaveBeenCalled();
      await service.all(caller, { nBundledetailid: CASE, jFilter: goodFilter } as never);
      expect(sp.call).toHaveBeenCalledTimes(1);
    });
  });
});
