jest.mock('firebase-admin', () => ({
  apps: [] as unknown[],
  initializeApp: jest.fn(),
  credential: { cert: jest.fn((account: unknown) => ({ cert: account })) },
  messaging: jest.fn(),
}));
jest.mock('@app/global/utility/firebase/firebase-service-account', () => {
  const actual = jest.requireActual('@app/global/utility/firebase/firebase-service-account');
  return { ...actual, loadFirebaseServiceAccount: jest.fn() };
});

import { Logger } from '@nestjs/common';
import * as admin from 'firebase-admin';
import { loadFirebaseServiceAccount } from '@app/global/utility/firebase/firebase-service-account';
import { NotificationService } from './notification.service';

/*
 * FB1 (2026-12-16): socket-app reads the Firebase key when it starts (loadFirebaseServiceAccount), so the key is no
 * longer bundled into dist/apps/socket-app/main.js. With no usable key, push is unavailable and the inbox keeps working.
 */

const ACCOUNT = Object.freeze({ project_id: 'demo', client_email: 'push@demo.test', private_key: '-----BEGIN PRIVATE KEY-----\nFAKE\n-----END PRIVATE KEY-----\n' });
const load = loadFirebaseServiceAccount as jest.MockedFunction<typeof loadFirebaseServiceAccount>;
const create = () => new NotificationService({} as never);

describe('NotificationService Firebase key (FB1)', () => {
  let warn: jest.SpyInstance;

  beforeEach(() => {
    jest.clearAllMocks();
    (admin as unknown as { apps: unknown[] }).apps.length = 0;
    warn = jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
  });
  afterEach(() => warn.mockRestore());

  it('starts Firebase with the key read at start-up', () => {
    load.mockReturnValue({ ok: true, path: '/srv/api/etabella-firebase.json', account: ACCOUNT });
    create();
    expect(load).toHaveBeenCalledTimes(1);
    expect(admin.credential.cert).toHaveBeenCalledWith(ACCOUNT);
    expect(admin.initializeApp).toHaveBeenCalledWith({ credential: { cert: ACCOUNT }, databaseURL: 'https://etabella-fcm.firebaseio.com' });
    expect(warn).not.toHaveBeenCalled();
  });

  it('does not start Firebase twice in one process', () => {
    load.mockReturnValue({ ok: true, path: '/srv/api/etabella-firebase.json', account: ACCOUNT });
    (admin as unknown as { apps: unknown[] }).apps.push({});
    create();
    expect(admin.initializeApp).not.toHaveBeenCalled();
  });

  it('with no usable key: push unavailable, says where it looked and why, inbox still on', async () => {
    load.mockReturnValue({ ok: false, reason: 'no-private-key', path: '/srv/api/etabella-firebase.json' });
    const service = create();
    expect(admin.initializeApp).not.toHaveBeenCalled();
    const said = warn.mock.calls.map((c) => c.join(' ')).join('\n');
    expect(said).toContain('/srv/api/etabella-firebase.json');
    expect(said).toContain('no private key');
    expect(said).toContain('inbox remains enabled');
    (admin.messaging as jest.Mock).mockImplementation(() => { throw new Error('no default app'); });
    await expect(service.notification('t', 'm', 'token', 'case')).resolves.toEqual({ msg: -1, res: 'Push unavailable' });
  });

  it('when Firebase refuses the key: the same warning as before, nothing thrown', () => {
    load.mockReturnValue({ ok: true, path: '/srv/api/etabella-firebase.json', account: ACCOUNT });
    (admin.initializeApp as jest.Mock).mockImplementationOnce(() => { throw new Error('bad credential'); });
    expect(() => create()).not.toThrow();
    expect(warn).toHaveBeenCalledWith('Push notifications are unavailable; the inbox remains enabled');
  });
});
