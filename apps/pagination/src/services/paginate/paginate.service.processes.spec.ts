jest.mock('child_process', () => ({ spawn: jest.fn(), exec: jest.fn() }));

import { isolatedSmokeMocker } from '@app/global/testing/isolated-smoke-mocker';
import { Test, TestingModule } from '@nestjs/testing';
import { PaginateService, PAGINATION_FAIL } from './paginate.service';

/** Admin > Processes: pagination reports each task as a run (plan auto-hyperlink-2026-12-15, phase A). */
describe('PaginateService reports to Admin > Processes', () => {
  let service: PaginateService;
  let calls: { fn: string; params: Record<string, any> }[];
  let n: number;

  beforeEach(async () => {
    const module: TestingModule = await Test.createTestingModule({ providers: [PaginateService] })
      .useMocker(isolatedSmokeMocker).compile();
    service = module.get(PaginateService);
    calls = [];
    n = 0;
    (service as any).db.executeRef.mockImplementation(async (fn: string, params: Record<string, any>) => {
      calls.push({ fn, params: { ...params } });
      if (fn === 'process_start') return { success: true, data: [[{ msg: 1, nProcessid: `run-${++n}` }]] };
      if (fn === 'process_update' || fn === 'process_item') return { success: true, data: [[{ msg: 1, bCancel: false }]] };
      if (fn === 'pagination_update_progress') {
        return { success: true, data: [[{ comp_progres: 0, total_prog: 9, cStatus: 'P', nCaseid: 'c', jUsers: [] }]] };
      }
      return { success: true, data: [[]] };
    });
    jest.spyOn(service, 'processJsonData').mockResolvedValue(true);
  });

  const files = (k: number) => Array.from({ length: k }, (_, i) => ({ nID: `f${i + 1}`, cTab: `A${i + 1}`, cPath: `p/a${i + 1}.pdf` }));
  const starts = () => calls.filter(c => c.fn === 'process_start').map(c => c.params);
  const last = (fn: string) => calls.filter(c => c.fn === fn).at(-1)?.params;

  it('a new pagination task opens a running pagination run for its case and section, with its file count', async () => {
    await service.processPaginationData(
      { jsonData: files(3), nCaseid: 'c', nPtaskid: 't1', jUsers: [], nLogid: 'l' },
      { nMasterid: 'u', nSectionid: 's' });
    expect(starts()).toEqual([expect.objectContaining({
      cKind: 'pagination', nCaseid: 'c', nSectionid: 's', nMasterid: 'u', nTotal: 3, cStatus: 'running', bCancellable: false,
    })]);
  });

  it('a task added to a running one of the same case gets its own run', async () => {
    await service.processPaginationData({ jsonData: files(2), nCaseid: 'c', nPtaskid: 't1', jUsers: [], nLogid: 'l' }, { nMasterid: 'u' });
    await service.processPaginationData({ jsonData: files(1), nCaseid: 'c', nPtaskid: 't2', jUsers: [], nLogid: 'l' }, { nMasterid: 'v' });
    expect(starts().map(s => [s['nMasterid'], s['nTotal']])).toEqual([['u', 2], ['v', 1]]);
  });

  it('each file outcome is counted on the run of its own task; a failed file is listed with its reason', async () => {
    await service.processPaginationData({ jsonData: files(2), nCaseid: 'c', nPtaskid: 't1', jUsers: [], nLogid: 'l' }, { nMasterid: 'u' });
    await service.processPaginationData({ jsonData: files(1), nCaseid: 'c', nPtaskid: 't2', jUsers: [], nLogid: 'l' }, { nMasterid: 'v' });
    await service.update_progress('t1', 'u', 'l', { nID: 'f1', cTab: 'A1' }, 'C');
    await service.update_progress('t1', 'u', 'l', { nID: 'x1', cTab: 'B1', nNPtaskid: 't2' }, 'F', undefined, PAGINATION_FAIL.noTab);
    expect(last('process_item')).toEqual({ nProcessid: 'run-2', nBundledetailid: 'x1', cName: 'Tab B1', cResult: 'failed',
      cReason: 'The file has no tab.' });
    expect(calls.filter(c => c.fn === 'process_update' && c.params['nProcessid'] === 'run-2').at(-1)?.params)
      .toEqual(expect.objectContaining({ cStatus: 'failed', nFailed: 1, nDone: 0 }));
  });

  it('Stop on the Documents page ends the run as cancelled, and the runs of tasks added to it', async () => {
    await service.processPaginationData({ jsonData: files(2), nCaseid: 'c', nPtaskid: 't1', jUsers: [], nLogid: 'l' }, { nMasterid: 'u' });
    await service.processPaginationData({ jsonData: files(1), nCaseid: 'c', nPtaskid: 't2', jUsers: [], nLogid: 'l' }, { nMasterid: 'v' });
    await service.update_final('t1', 'u', 'S'); // what PaginationdataService.stopPaginationData calls
    const ended = calls.filter(c => c.fn === 'process_update' && c.params['cStatus'] === 'cancelled').map(c => c.params['nProcessid']);
    expect(ended.sort()).toEqual(['run-1', 'run-2']);
  });

  it('a task that shows exhibit numbers gets them on its jobs before the files are processed', async () => {
    const id = '0b0f3c3e-1111-4a4a-9a9a-000000000001';
    (service as any).db.rowQuery.mockResolvedValue({ success: true, data: [{ nID: id, cExhibitno: 'C-12' }] });
    const jobs = [{ nID: id, cTab: 'A1', cPath: 'p/a1.pdf', jPagination: { label: 'both' } }];
    await service.processPaginationData({ jsonData: jobs, nCaseid: 'c', nPtaskid: 't1', jUsers: [], nLogid: 'l' }, { nMasterid: 'u' });
    expect((service as any).db.rowQuery).toHaveBeenCalledTimes(1);
    expect(service.processJsonData).toHaveBeenCalledWith([expect.objectContaining({ nID: id, cExhibit: 'C-12' })], 't1', 'u', 'l', 'c');
  });

  it('a task that shows only tab references asks the database nothing more', async () => {
    await service.processPaginationData({ jsonData: files(2), nCaseid: 'c', nPtaskid: 't1', jUsers: [], nLogid: 'l' }, { nMasterid: 'u' });
    expect((service as any).db.rowQuery).not.toHaveBeenCalled();
  });

  it('a database that cannot record the run still paginates', async () => {
    (service as any).db.executeRef.mockImplementation(async (fn: string) => {
      if (fn.startsWith('process_')) throw new Error('down');
      return { success: true, data: [[]] };
    });
    await expect(service.processPaginationData(
      { jsonData: files(1), nCaseid: 'c', nPtaskid: 't1', jUsers: [], nLogid: 'l' }, { nMasterid: 'u' })).resolves.toBe(true);
    expect(service.processJsonData).toHaveBeenCalled();
  });
});
