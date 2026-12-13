import { DbService } from './db.service';
import { ADVANCED_NOT_ALLOWED, ADVANCED_VIEW_ONLY, CASE_MODE_SQL } from '@app/permissions';

describe('case mode at the shared cloud write boundary', () => {
  it('never builds or runs an Advanced write from an old Essential tab', async () => {
    const service = Object.create(DbService.prototype) as DbService;
    const client = { query: jest.fn().mockResolvedValue({ rows: [{ cUIMode: 'E' }] }), release: jest.fn() };
    (service as any).pool = { connect: jest.fn().mockResolvedValue(client) };
    service.queryBuilder = { buildQuery: jest.fn() } as any;
    service.query = jest.fn();
    const result = await service.executeRef('task_insert', { nMasterid: '10000000-0000-4000-8000-000000000001', nCaseid: '20000000-0000-4000-8000-000000000001', permission: 'N' });
    expect(result).toEqual({ success: false, error: ADVANCED_VIEW_ONLY, code: 'forbidden' });
    expect(service.queryBuilder.buildQuery).not.toHaveBeenCalled(); expect(service.query).not.toHaveBeenCalled();
    expect(client.query).toHaveBeenLastCalledWith('ROLLBACK'); expect(client.release).toHaveBeenCalledTimes(1);
  });
  it('holds the case mode lock through the stored procedure and commits the save before releasing it', async () => {
    const service = Object.create(DbService.prototype) as DbService;
    const client = { query: jest.fn(async (sql: string) => sql === 'write;fetch'
      ? [{ command: 'SELECT', rows: [] }, { command: 'FETCH', rows: [{ msg: 1 }] }]
      : { rows: [{ cUIMode: 'A' }] }), release: jest.fn() };
    (service as any).pool = { connect: jest.fn().mockResolvedValue(client) };
    service.queryBuilder = { buildQuery: jest.fn().mockReturnValue('write;fetch') } as any;
    const result = await service.executeRef('task_insert', { nMasterid: '10000000-0000-4000-8000-000000000001', nCaseid: '20000000-0000-4000-8000-000000000001', permission: 'N' });
    expect(result).toEqual({ success: true, data: [[{ msg: 1 }]] });
    expect(client.query.mock.calls.map(c => c[0])).toEqual(['BEGIN', expect.stringContaining('FOR SHARE'), 'write;fetch', 'COMMIT']);
    expect(client.release).toHaveBeenCalledTimes(1);
  });
});

describe('Workspace card D4 at the shared cloud write boundary: the Private Analysis Group writes', () => {
  const USER = '10000000-0000-4000-8000-000000000001';
  const CASE = '20000000-0000-4000-8000-000000000001';
  it('refuses a group write before the procedure when Advanced is stored but Use Advanced mode is off', async () => {
    const service = Object.create(DbService.prototype) as DbService;
    const pool = { query: jest.fn(async (sql: string) => ({ rows: sql === CASE_MODE_SQL ? [{ cUIMode: 'E', bAdvancedDenied: true }] : [] })) };
    (service as any).pool = pool;
    service.queryBuilder = { buildQuery: jest.fn() } as any;
    service.query = jest.fn();
    const result = await service.executeRef('workspace_private_groups', { nMasterid: USER, nCaseid: CASE, operation: 'create', cName: 'G' });
    expect(result).toEqual({ success: false, error: ADVANCED_NOT_ALLOWED, code: 'forbidden' });
    expect(pool.query).toHaveBeenCalledWith(CASE_MODE_SQL, [USER, CASE]);
    expect(service.queryBuilder.buildQuery).not.toHaveBeenCalled(); expect(service.query).not.toHaveBeenCalled();
  });
  it('runs the procedure as before otherwise, and never checks a group list', async () => {
    const service = Object.create(DbService.prototype) as DbService;
    const pool = { query: jest.fn(async () => ({ rows: [{ cUIMode: 'E', bAdvancedDenied: false }] })) };
    (service as any).pool = pool;
    service.queryBuilder = { buildQuery: jest.fn().mockReturnValue('sp') } as any;
    service.query = jest.fn(async () => ({ success: true, data: [[{ msg: -1, value: 'Switch to Advanced to manage Private Groups' }]] }));
    const write = await service.executeRef('workspace_private_groups', { nMasterid: USER, nCaseid: CASE, operation: 'create', cName: 'G' });
    expect(write).toEqual({ success: true, data: [[{ msg: -1, value: 'Switch to Advanced to manage Private Groups' }]] });
    pool.query.mockClear();
    await service.executeRef('workspace_private_groups', { nMasterid: USER, nCaseid: CASE, operation: 'list' });
    expect(pool.query).not.toHaveBeenCalled();
  });
});
