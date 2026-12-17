import { BadRequestException } from '@nestjs/common';
import { ProcessesService } from './processes.service';

const CASE = '11111111-1111-1111-1111-111111111111';
const ME = 'c0000000-0000-0000-0000-00000000000a';
const RUN = 'f0000000-0000-0000-0000-000000000001';

/** Fake DbService: rowQuery answers the Case Admin check; executeRef records the procedure calls. */
function fakeDb(opts: { caseAdmin?: boolean; rows?: Record<string, unknown>[]; fail?: boolean } = {}) {
  const calls: { fn: string; params: Record<string, unknown> }[] = [];
  return {
    calls,
    async rowQuery() {
      return { success: true, data: opts.caseAdmin ? [{ '?column?': 1 }] : [] };
    },
    async executeRef(fn: string, params: Record<string, unknown>) {
      calls.push({ fn, params: { ...params } });
      if (opts.fail) return { success: false, error: 'db' };
      return { success: true, data: [opts.rows ?? [{ msg: 1, nProcessid: RUN, nResultTotal: 1 }]] };
    },
  };
}

describe('ProcessesService', () => {
  it('a super admin sees every case (cView all), with or without a case', async () => {
    const db = fakeDb();
    const svc = new ProcessesService(db as never);
    await svc.list({ nMasterid: ME }, true);
    expect(db.calls[0]).toEqual({ fn: 'process_list', params: { cView: 'all', nCaseid: null, nMasterid: ME, cKind: null,
      cStatus: null, nPage: 1, nPageSize: 25 } });
  });

  it('a Case Admin sees the whole case (cView case)', async () => {
    const db = fakeDb({ caseAdmin: true });
    await new ProcessesService(db as never).list({ nCaseid: CASE, nMasterid: ME, cKind: 'hyperlink', cStatus: 'open', nPage: 2, nPageSize: 10 }, false);
    expect(db.calls[0].params).toEqual({ cView: 'case', nCaseid: CASE, nMasterid: ME, cKind: 'hyperlink', cStatus: 'open', nPage: 2, nPageSize: 10 });
  });

  it('a member sees only the runs they started (cView own)', async () => {
    const db = fakeDb({ caseAdmin: false });
    await new ProcessesService(db as never).list({ nCaseid: CASE, nMasterid: ME }, false);
    expect(db.calls[0].params['cView']).toBe('own');
  });

  it('someone who is not a super admin must name a case', async () => {
    const db = fakeDb();
    await expect(new ProcessesService(db as never).list({ nMasterid: ME }, false)).rejects.toBeInstanceOf(BadRequestException);
    expect(db.calls).toHaveLength(0);
  });

  it('list answers the rows and the total', async () => {
    const rows = [{ msg: 1, nProcessid: RUN, nResultTotal: 7 }, { msg: 1, nProcessid: 'x', nResultTotal: 7 }];
    const res = await new ProcessesService(fakeDb({ caseAdmin: true, rows }) as never).list({ nCaseid: CASE, nMasterid: ME }, false);
    expect(res).toEqual({ msg: 1, value: rows, nTotal: 7, cView: 'case' });
  });

  it('an empty page answers no rows and total 0', async () => {
    const res = await new ProcessesService(fakeDb({ caseAdmin: true, rows: [] }) as never).list({ nCaseid: CASE, nMasterid: ME }, false);
    expect(res).toEqual({ msg: 1, value: [], nTotal: 0, cView: 'case' });
  });

  it('a refusal of the procedure is passed on', async () => {
    const rows = [{ msg: -1, value: 'The request is not valid.' }];
    const res = await new ProcessesService(fakeDb({ caseAdmin: true, rows }) as never).list({ nCaseid: CASE, nMasterid: ME }, false);
    expect(res).toEqual({ msg: -1, value: 'The request is not valid.' });
  });

  it('a database failure says so', async () => {
    const res = await new ProcessesService(fakeDb({ caseAdmin: true, fail: true }) as never).list({ nCaseid: CASE, nMasterid: ME }, false);
    expect(res).toEqual({ msg: -1, value: 'Failed to read the processes.' });
  });

  it('one passes the run id and the view', async () => {
    const db = fakeDb({ caseAdmin: true });
    const res = await new ProcessesService(db as never).one({ nCaseid: CASE, nProcessid: RUN, nMasterid: ME }, false);
    expect(db.calls[0]).toEqual({ fn: 'process_get', params: { cView: 'case', nCaseid: CASE, nMasterid: ME, nProcessid: RUN } });
    expect(res).toEqual({ msg: 1, value: { msg: 1, nProcessid: RUN, nResultTotal: 1 } });
  });

  it('summary passes the view', async () => {
    const db = fakeDb({ caseAdmin: false });
    await new ProcessesService(db as never).summary({ nCaseid: CASE, nMasterid: ME }, false);
    expect(db.calls[0]).toEqual({ fn: 'process_summary', params: { cView: 'own', nCaseid: CASE, nMasterid: ME } });
  });

  it('cancel passes the run id and the view, and answers the procedure', async () => {
    const db = fakeDb({ caseAdmin: true, rows: [{ msg: 1, value: 'Cancel requested.' }] });
    const res = await new ProcessesService(db as never).cancel({ nCaseid: CASE, nProcessid: RUN, nMasterid: ME }, false);
    expect(db.calls[0]).toEqual({ fn: 'process_cancel', params: { cView: 'case', nCaseid: CASE, nMasterid: ME, nProcessid: RUN } });
    expect(res).toEqual({ msg: 1, value: 'Cancel requested.' });
  });
});
