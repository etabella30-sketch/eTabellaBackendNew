jest.mock('firebase-admin', () => ({
  apps: [],
  initializeApp: jest.fn(),
  credential: { cert: jest.fn((account: unknown) => ({ cert: account })) },
  messaging: jest.fn(),
}));
jest.mock('@app/global/utility/firebase/firebase-service-account', () => {
  const actual = jest.requireActual('@app/global/utility/firebase/firebase-service-account');
  return { ...actual, loadFirebaseServiceAccount: jest.fn() };
});

import * as admin from 'firebase-admin';
import { loadFirebaseServiceAccount } from '@app/global/utility/firebase/firebase-service-account';
import { FirebaseService } from './firebase.service';

/*
 * FB1 (2026-12-16): realtime-server reads the Firebase key when it starts (loadFirebaseServiceAccount), so the key is
 * no longer bundled into dist/apps/realtime-server/main.js. With no usable key, push stays off as before.
 */

const ACCOUNT = Object.freeze({ project_id: 'demo', client_email: 'push@demo.test', private_key: '-----BEGIN PRIVATE KEY-----\nFAKE\n-----END PRIVATE KEY-----\n' });
const load = loadFirebaseServiceAccount as jest.MockedFunction<typeof loadFirebaseServiceAccount>;
const create = () => new FirebaseService({} as never, {} as never, {} as never);
const enabled = (service: FirebaseService): boolean => (service as unknown as { firebaseEnabled: boolean }).firebaseEnabled;

describe('FirebaseService key (FB1)', () => {
  let warn: jest.SpyInstance;
  let log: jest.SpyInstance;

  beforeEach(() => {
    jest.clearAllMocks();
    warn = jest.spyOn(console, 'warn').mockImplementation(() => undefined);
    log = jest.spyOn(console, 'log').mockImplementation(() => undefined);
  });
  afterEach(() => {
    warn.mockRestore();
    log.mockRestore();
  });

  it('starts Firebase with the key read at start-up', () => {
    load.mockReturnValue({ ok: true, path: '/srv/api/etabella-firebase.json', account: ACCOUNT });
    const service = create();
    expect(load).toHaveBeenCalledTimes(1);
    expect(admin.credential.cert).toHaveBeenCalledWith(ACCOUNT);
    expect(admin.initializeApp).toHaveBeenCalledWith({ credential: { cert: ACCOUNT }, databaseURL: 'https://etabella-fcm.firebaseio.com' });
    expect(enabled(service)).toBe(true);
  });

  it('stays off with no usable key, says where it looked and why, and never sends', async () => {
    load.mockReturnValue({ ok: false, reason: 'missing', path: '/srv/api/etabella-firebase.json' });
    const service = create();
    expect(admin.initializeApp).not.toHaveBeenCalled();
    expect(enabled(service)).toBe(false);
    const said = warn.mock.calls.map((c) => c.join(' ')).join('\n');
    expect(said).toContain('/srv/api/etabella-firebase.json');
    expect(said).toContain('no file');
    await expect(service.sendNotification(1, 't', 'm', 'token')).resolves.toEqual({ msg: -1, res: 'Firebase not initialized', nNTid: 1 });
    expect(admin.messaging).not.toHaveBeenCalled();
  });

  it('stays off when Firebase refuses the key', () => {
    load.mockReturnValue({ ok: true, path: '/srv/api/etabella-firebase.json', account: ACCOUNT });
    (admin.initializeApp as jest.Mock).mockImplementationOnce(() => { throw new Error('bad credential'); });
    const error = jest.spyOn(console, 'error').mockImplementation(() => undefined);
    try {
      expect(enabled(create())).toBe(false);
    } finally {
      error.mockRestore();
    }
  });
});
