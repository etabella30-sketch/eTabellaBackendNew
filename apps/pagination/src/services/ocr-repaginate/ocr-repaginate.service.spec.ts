import { OcrRepaginateService, REPAGINATE_JOB_OPTIONS } from './ocr-repaginate.service';

/**
 * OCR 2026-12-16, decision D11 (a): a file OCR'd after it was paginated gets its own stamp again. The database builds
 * the one-file pagination task from the file's saved numbers and style (et_ocr3_repaginate_next); this runner puts it
 * on the pagination queue exactly as the other pagination routes do, and reports back (et_ocr3_repaginate_done).
 */
describe('OcrRepaginateService', () => {
  let db: { executeRef: jest.Mock };
  let queue: { add: jest.Mock };
  let log: { error: jest.Mock; info: jest.Mock; log: jest.Mock };
  let config: { get: jest.Mock };
  let service: OcrRepaginateService;
  const task = (n: number) => ({
    msg: 1, nJobid: `job${n}`, nBundledetailid: `f${n}`, jsonData: [{ nID: `f${n}`, cRefpage: '12-20' }],
    nPtaskid: `pt${n}`, nCaseid: 'case1', jUsers: ['u1'], nLogid: `log${n}`, nMasterid: 'u1',
  });
  const next = (...rows: Record<string, any>[]) => {
    const answers = rows.map((r) => ({ success: true, data: [[r]] }));
    db.executeRef.mockImplementation(async (fn: string) =>
      fn === 'ocr3_repaginate_next' ? (answers.shift() ?? { success: true, data: [[{ msg: 0 }]] }) : { success: true, data: [[{ msg: 1 }]] });
  };
  const calls = (fn: string) => db.executeRef.mock.calls.filter((c) => c[0] === fn).map((c) => c[1]);

  beforeEach(() => {
    db = { executeRef: jest.fn() };
    queue = { add: jest.fn().mockResolvedValue({ id: 1 }) };
    log = { error: jest.fn(), info: jest.fn(), log: jest.fn() };
    config = { get: jest.fn() };
    service = new OcrRepaginateService(db as any, queue as any, log as any, config as any);
  });

  afterEach(() => service.onModuleDestroy());

  it('queues each waiting file like the other pagination routes and reports it done', async () => {
    next(task(1), task(2));
    await expect(service.tick()).resolves.toBe(2);
    expect(queue.add).toHaveBeenCalledTimes(2);
    expect(queue.add).toHaveBeenNthCalledWith(1, 'PAGINATION', {
      res: { jsonData: task(1).jsonData, nCaseid: 'case1', nPtaskid: 'pt1', jUsers: ['u1'], nLogid: 'log1' },
      body: { nMasterid: 'u1', nCaseid: 'case1' },
    }, REPAGINATE_JOB_OPTIONS);
    expect(calls('ocr3_repaginate_done')).toEqual([{ nJobid: 'job1', cResult: 'done' }, { nJobid: 'job2', cResult: 'done' }]);
  });

  it('uses the same job options as the user-started pagination routes', () => {
    expect(REPAGINATE_JOB_OPTIONS).toEqual({ removeOnComplete: true, removeOnFail: true, timeout: 3600000, attempts: 3, backoff: 300000 });
  });

  it('does nothing when no file waits', async () => {
    next();
    await expect(service.tick()).resolves.toBe(0);
    expect(queue.add).not.toHaveBeenCalled();
    expect(calls('ocr3_repaginate_done')).toEqual([]);
  });

  it('reports failed, with the reason, when the queue refuses the task, and goes on with the next file', async () => {
    next(task(1), task(2));
    queue.add.mockRejectedValueOnce(new Error('redis down'));
    await expect(service.tick()).resolves.toBe(1);
    expect(calls('ocr3_repaginate_done')).toEqual([
      { nJobid: 'job1', cResult: 'failed', cError: 'Pagination could not be queued: redis down' },
      { nJobid: 'job2', cResult: 'done' },
    ]);
  });

  it('stops quietly when the database fails, and logs that once per 10 minutes', async () => {
    db.executeRef.mockResolvedValue({ success: false, error: 'function et_ocr3_repaginate_next does not exist' });
    await expect(service.tick()).resolves.toBe(0);
    await expect(service.tick()).resolves.toBe(0);
    expect(log.error).toHaveBeenCalledTimes(1);
    db.executeRef.mockRejectedValue(new Error('connection lost'));
    await expect(service.tick()).resolves.toBe(0);
    expect(queue.add).not.toHaveBeenCalled();
  });

  it('takes at most 20 files per round', async () => {
    next(...Array.from({ length: 25 }, (_, i) => task(i)));
    await expect(service.tick()).resolves.toBe(20);
  });

  it('never runs two rounds at once', async () => {
    let release!: () => void;
    db.executeRef.mockImplementationOnce(() => new Promise((r) => { release = () => r({ success: true, data: [[{ msg: 0 }]] }); }));
    const first = service.tick();
    await expect(service.tick()).resolves.toBe(0);
    release();
    await first;
    expect(calls('ocr3_repaginate_next')).toHaveLength(1);
  });

  it('polls every OCR_REPAGINATE_POLL_MS (default 30 s); 0 turns it off', () => {
    jest.useFakeTimers();
    try {
      const tick = jest.spyOn(service, 'tick').mockResolvedValue(0);
      config.get.mockReturnValue(undefined);
      service.onModuleInit();
      jest.advanceTimersByTime(30000);
      expect(tick).toHaveBeenCalledTimes(1);
      service.onModuleDestroy();
      tick.mockClear();
      config.get.mockReturnValue('0');
      service.onModuleInit();
      jest.advanceTimersByTime(120000);
      expect(tick).not.toHaveBeenCalled();
    } finally {
      jest.useRealTimers();
    }
  });
});
