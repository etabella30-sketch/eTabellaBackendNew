import { AutolinkService } from './autolink.service';

const BODY = { nCaseid: 'c', nSectionid: 's', nBundleid: 'b', nBundledetailid: undefined as any, nMasterid: 'u' };
const SCOPE = { msg: 1, cScope: 'DA1 Claimant and its folders', jFiles: [{ id: 'f1' }, { id: 'f2' }], jRefs: [] };

function make(opts: { scope?: any; scopeThrows?: boolean; lock?: string; queueFails?: boolean; users?: any[] } = {}) {
  const calls: { fn: string; params: any }[] = [];
  const db = {
    executeRef: jest.fn(async (fn: string, params: any) => {
      calls.push({ fn, params });
      if (fn === 'autolink_scope') {
        if (opts.scopeThrows) throw new Error('down');
        return { success: true, data: [[opts.scope ?? SCOPE]] };
      }
      if (fn === 'process_start') return { success: true, data: [[{ msg: 1, nProcessid: 'run-1' }]] };
      if (fn === 'notifications_caseusers') return { success: true, data: [opts.users ?? []] };
      return { success: true, data: [[{ msg: 1, bCancel: false }]] };
    }),
  };
  const lock = {
    acquire: jest.fn(async () => (opts.lock ?? 'ok') as any),
    renew: jest.fn(async () => undefined),
    release: jest.fn(async () => undefined),
  };
  const queue = { add: jest.fn(async () => { if (opts.queueFails) throw new Error('redis'); return {}; }) };
  const utility = { emit: jest.fn() };
  const config = { get: (k: string) => ({ pythonV: 'python3', PY_HYPERLINK: '/srv/assets/pythons/hyperlink/hyperlinking.py' } as any)[k] };
  const service = new AutolinkService(db as any, config as any, queue as any, utility as any, lock as any);
  return { service, calls, lock, queue, utility, db };
}

describe('AutolinkService.start', () => {
  it('checks the scope, takes the section, records a waiting run that can be cancelled, and queues it', async () => {
    const { service, calls, lock, queue } = make();
    await expect(service.start(BODY)).resolves.toEqual({ msg: 1, value: 'Auto hyperlink started.', nProcessid: 'run-1', nTotal: 2,
      cScope: 'DA1 Claimant and its folders' });
    expect(calls[0]).toEqual({ fn: 'autolink_scope', params: { nCaseid: 'c', nSectionid: 's', nBundleid: 'b', nBundledetailid: null } });
    expect(lock.acquire).toHaveBeenCalledWith('s', expect.any(String));
    const owner = (lock.acquire.mock.calls[0] as any[])[1];
    expect(calls.find(c => c.fn === 'process_start')!.params).toEqual(expect.objectContaining({ cKind: 'hyperlink', nCaseid: 'c',
      nSectionid: 's', nBundleid: 'b', nMasterid: 'u', nTotal: 2, cStatus: 'waiting', bCancellable: true, cScope: 'DA1 Claimant and its folders' }));
    expect(queue.add).toHaveBeenCalledWith('AUTOLINK', { nProcessid: 'run-1', lockOwner: owner, nCaseid: 'c', nSectionid: 's',
      nBundleid: 'b', nBundledetailid: null, nMasterid: 'u', cKinds: 'TE' }, { attempts: 1, removeOnComplete: true, removeOnFail: true });
  });

  it('a run of one kind is queued with it and labelled so in Admin > Processes (v2.1)', async () => {
    const { service, calls, queue } = make();
    await expect(service.start({ ...BODY, cKinds: 'T' })).resolves.toEqual(expect.objectContaining({ msg: 1, cKinds: 'T',
      cScope: 'DA1 Claimant and its folders, tab references only' }));
    expect(calls.find(c => c.fn === 'process_start')!.params.cScope).toBe('DA1 Claimant and its folders, tab references only');
    expect((queue.add.mock.calls[0] as any[])[1]).toEqual(expect.objectContaining({ cKinds: 'T' }));
    const ex = make();
    await ex.service.start({ ...BODY, cKinds: 'E' });
    expect(ex.calls.find(c => c.fn === 'process_start')!.params.cScope).toBe('DA1 Claimant and its folders, exhibit numbers only');
  });

  it('a scope the database refuses is answered with its reason; nothing is locked or recorded', async () => {
    const { service, lock, calls } = make({ scope: { msg: -1, value: 'The folder is not in this section.' } });
    await expect(service.start(BODY)).resolves.toEqual({ msg: -1, value: 'The folder is not in this section.' });
    expect(lock.acquire).not.toHaveBeenCalled();
    expect(calls.some(c => c.fn === 'process_start')).toBe(false);
  });

  it('no PDF to link is said plainly', async () => {
    const { service, lock } = make({ scope: { ...SCOPE, jFiles: [] } });
    await expect(service.start(BODY)).resolves.toEqual({ msg: -1, value: 'There is no PDF to link here.' });
    expect(lock.acquire).not.toHaveBeenCalled();
  });

  it('a section already being linked is refused', async () => {
    const { service, queue } = make({ lock: 'busy' });
    await expect(service.start(BODY)).resolves.toEqual({ msg: -1,
      value: 'Auto hyperlink is already running in this section. Wait for it to finish, or see Admin > Processes.' });
    expect(queue.add).not.toHaveBeenCalled();
  });

  it('database or Redis down: "Try again"', async () => {
    await expect(make({ scopeThrows: true }).service.start(BODY)).resolves.toEqual({ msg: -1, value: 'Try again' });
    await expect(make({ lock: 'down' }).service.start(BODY)).resolves.toEqual({ msg: -1, value: 'Try again' });
  });

  it('a run that cannot be queued is ended as failed and the section is freed', async () => {
    const { service, calls, lock } = make({ queueFails: true });
    await expect(service.start(BODY)).resolves.toEqual({ msg: -1, value: 'Try again' });
    expect(calls.filter(c => c.fn === 'process_update').at(-1)!.params).toEqual(expect.objectContaining({ nProcessid: 'run-1',
      cStatus: 'failed', cMessage: 'The run could not be queued.' }));
    expect(lock.release).toHaveBeenCalledWith('s', (lock.acquire.mock.calls[0] as any[])[1]);
  });
});

describe('AutolinkService.notifyStarter (the end notice goes to the person who ran it only)', () => {
  it('sends one notice to the starter, none to the other members', async () => {
    const users = [{ nUserid: 'u', cCaseno: 'ICC 1', cToken: 't1' }, { nUserid: 'v', cCaseno: 'ICC 1', cToken: 't2' }];
    const { service, utility } = make({ users });
    await service.notifyStarter({ nCaseid: 'c', nMasterid: 'u', ok: true, message: '3 links in 3 files.' });
    expect(utility.emit).toHaveBeenCalledTimes(1);
    expect(utility.emit).toHaveBeenCalledWith(expect.objectContaining({ nUserid: 'u', cTitle: 'Auto hyperlink',
      cMsg: 'Auto hyperlink finished: 3 links in 3 files. | Case no. ICC 1', nRefuserid: 'u' }), 'notification');
  });

  it('an automatic run (no person) sends nothing', async () => {
    const { service, utility, db } = make({ users: [{ nUserid: 'u' }] });
    await service.notifyStarter({ nCaseid: 'c', nMasterid: null, ok: true, message: 'x' });
    expect(utility.emit).not.toHaveBeenCalled();
    expect(db.executeRef).not.toHaveBeenCalled();
  });
});
