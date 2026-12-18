/**
 * Owner decision D2 (2026-12-18): the cleaner of unfinished uploads has three modes, UPLOAD_CLEANER_MODE:
 *  - "off" (the default: unset, empty or any value not listed here): nothing runs;
 *  - "dry-run": every hour a report of what the cleaner WOULD remove; nothing is removed (UploadCleanerDryRunService);
 *  - "on": the parts are removed, and ONLY when UPLOAD_CLEANER_ENABLED is also "true", exactly the switch it needed
 *    before. Neither switch alone removes anything (turning removal on is never easier than it was).
 */
import { UploadCleanerService, cleanerMode, parseCleanerMode } from './upload-cleaner.service';

function setup(env: Record<string, string> = {}) {
  const redis = { keyExists: jest.fn(async () => 0) };
  const logs = { info: jest.fn(), error: jest.fn(), warn: jest.fn() };
  const config = { get: (k: string) => env[k] };
  const cleaner = new UploadCleanerService(config as any, redis as any, logs as any);
  const sweep = jest.spyOn(cleaner, 'sweep').mockResolvedValue({ removedFolders: [], removedStrayParts: [] });
  return { cleaner, logs, sweep, config };
}

describe('upload cleaner mode (D2, 2026-12-18)', () => {
  afterEach(() => jest.useRealTimers());

  describe('parseCleanerMode', () => {
    it('unset or empty is off', () => {
      for (const raw of [undefined, null, '', '   ']) expect(parseCleanerMode(raw)).toBe('off');
    });

    it('reads off, dry-run and on (any case, spaces around ignored)', () => {
      expect(parseCleanerMode('off')).toBe('off');
      expect(parseCleanerMode('dry-run')).toBe('dry-run');
      expect(parseCleanerMode(' DRY-RUN ')).toBe('dry-run');
      expect(parseCleanerMode('on')).toBe('on');
      expect(parseCleanerMode('On')).toBe('on');
    });

    it.each(['true', 'yes', '1', 'dryrun', 'dry_run', 'dry run', 'enabled', 'onn', 'remove', 'dry-run;on'])('an unknown value (%j) is off', (raw) => {
      expect(parseCleanerMode(raw)).toBe('off');
    });

    it('a value that is not a string is off', () => {
      for (const raw of [true, 1, {}, ['on']]) expect(parseCleanerMode(raw)).toBe('off');
    });
  });

  describe('cleanerMode: what the cleaner does', () => {
    const mode = (env: Record<string, string>) => cleanerMode({ get: (k: string) => env[k] });

    it('nothing set: off', () => {
      expect(mode({})).toBe('off');
    });

    it('UPLOAD_CLEANER_ENABLED=true alone (no mode): off, nothing is removed', () => {
      expect(mode({ UPLOAD_CLEANER_ENABLED: 'true' })).toBe('off');
    });

    it('mode "on" without UPLOAD_CLEANER_ENABLED=true: off', () => {
      for (const enabled of [undefined, '', 'false', '1', 'yes']) {
        expect(mode({ UPLOAD_CLEANER_MODE: 'on', ...(enabled === undefined ? {} : { UPLOAD_CLEANER_ENABLED: enabled }) })).toBe('off');
      }
    });

    it('mode "on" with UPLOAD_CLEANER_ENABLED=true: on', () => {
      expect(mode({ UPLOAD_CLEANER_MODE: 'on', UPLOAD_CLEANER_ENABLED: 'true' })).toBe('on');
      expect(mode({ UPLOAD_CLEANER_MODE: 'ON', UPLOAD_CLEANER_ENABLED: 'TRUE' })).toBe('on');
    });

    it('mode "dry-run": dry-run, also when UPLOAD_CLEANER_ENABLED is true (a dry run never removes)', () => {
      expect(mode({ UPLOAD_CLEANER_MODE: 'dry-run' })).toBe('dry-run');
      expect(mode({ UPLOAD_CLEANER_MODE: 'dry-run', UPLOAD_CLEANER_ENABLED: 'true' })).toBe('dry-run');
    });

    it('mode "off" or an unknown mode: off, also when UPLOAD_CLEANER_ENABLED is true', () => {
      expect(mode({ UPLOAD_CLEANER_MODE: 'off', UPLOAD_CLEANER_ENABLED: 'true' })).toBe('off');
      expect(mode({ UPLOAD_CLEANER_MODE: 'yes', UPLOAD_CLEANER_ENABLED: 'true' })).toBe('off');
    });
  });

  describe('the cleaner removes only in mode "on"', () => {
    it('dry-run (even with UPLOAD_CLEANER_ENABLED=true): no sweep, ever; logged as a dry run', () => {
      jest.useFakeTimers();
      const { cleaner, logs, sweep } = setup({ UPLOAD_CLEANER_MODE: 'dry-run', UPLOAD_CLEANER_ENABLED: 'true' });
      cleaner.onModuleInit();
      jest.advanceTimersByTime(48 * 3600 * 1000);
      expect(sweep).not.toHaveBeenCalled();
      expect(logs.info).toHaveBeenCalledWith(expect.stringMatching(/dry-run: nothing is removed/), 'upload/cleaner');
      cleaner.onModuleDestroy();
    });

    it('UPLOAD_CLEANER_ENABLED=true without a mode: no sweep; the log says why', () => {
      jest.useFakeTimers();
      const { cleaner, logs, sweep } = setup({ UPLOAD_CLEANER_ENABLED: 'true' });
      cleaner.onModuleInit();
      jest.advanceTimersByTime(5 * 3600 * 1000);
      expect(sweep).not.toHaveBeenCalled();
      expect(logs.info).toHaveBeenCalledWith(expect.stringMatching(/cleaner is off/), 'upload/cleaner');
      expect(logs.warn).toHaveBeenCalledWith(expect.stringMatching(/UPLOAD_CLEANER_MODE is not "on"/), 'upload/cleaner');
      cleaner.onModuleDestroy();
    });

    it('mode "on" without UPLOAD_CLEANER_ENABLED=true: no sweep; the log says why', () => {
      jest.useFakeTimers();
      const { cleaner, logs, sweep } = setup({ UPLOAD_CLEANER_MODE: 'on' });
      cleaner.onModuleInit();
      jest.advanceTimersByTime(5 * 3600 * 1000);
      expect(sweep).not.toHaveBeenCalled();
      expect(logs.warn).toHaveBeenCalledWith(expect.stringMatching(/UPLOAD_CLEANER_ENABLED is not "true"/), 'upload/cleaner');
      cleaner.onModuleDestroy();
    });

    it('mode "on" with UPLOAD_CLEANER_ENABLED=true: sweeps every hour', () => {
      jest.useFakeTimers();
      const { cleaner, sweep } = setup({ UPLOAD_CLEANER_MODE: 'on', UPLOAD_CLEANER_ENABLED: 'true' });
      cleaner.onModuleInit();
      jest.advanceTimersByTime(2 * 3600 * 1000);
      expect(sweep).toHaveBeenCalledTimes(2);
      cleaner.onModuleDestroy();
    });
  });
});
