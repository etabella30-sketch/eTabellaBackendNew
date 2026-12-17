/**
 * Upload redesign Phase 1 (G1 per-part checksums, D2 7-day retention): the helpers behind them.
 *  - a part's checksum is SHA-256 as 64 lower-case hex characters;
 *  - the checksum a part arrived with is kept beside it as `<n>.sha256`, written whole or not at all;
 *  - `<n>.sha256` and its temporary name are never taken for a part;
 *  - the last activity of an upload is its newest part or checksum file (the folder itself when it holds none).
 */
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import { createHash } from 'crypto';

import {
  DAY_MS, DEFAULT_PARTS_RETENTION_DAYS, isPartChecksum, lastPartActivity, listHeldParts, partsRetentionDays, readPartChecksum,
  removePartChecksum, sha256OfFile, writePartChecksum,
} from './upload-parts';

const sha = (data: string | Buffer) => createHash('sha256').update(data).digest('hex');
const at = (iso: string) => new Date(iso);

describe('part checksums (G1)', () => {
  let dir: string;
  beforeEach(() => { dir = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-sum-')); });
  afterEach(() => fs.rmSync(dir, { recursive: true, force: true }));

  describe('isPartChecksum', () => {
    it('accepts 64 lower-case hex characters only', () => {
      expect(isPartChecksum(sha('x'))).toBe(true);
      for (const bad of [sha('x').toUpperCase(), sha('x').slice(1), `${sha('x')}0`, `${sha('x').slice(1)}g`, '', ' ' + sha('x'),
        [sha('x')], 42, null, undefined]) {
        expect(isPartChecksum(bad)).toBe(false);
      }
    });
  });

  describe('sha256OfFile', () => {
    it('is the SHA-256 of the bytes on disk', async () => {
      const bytes = Buffer.from([0, 255, 10, 13, 0, 1, 2]);
      fs.writeFileSync(path.join(dir, 'p'), bytes);
      await expect(sha256OfFile(path.join(dir, 'p'))).resolves.toBe(sha(bytes));
    });

    it('of a file larger than one read (a stream reads 64 KB at a time)', async () => {
      const big = Buffer.alloc(300 * 1024 + 7, 7);
      big[0] = 1;
      big[big.length - 1] = 2;
      fs.writeFileSync(path.join(dir, 'big'), big);
      await expect(sha256OfFile(path.join(dir, 'big'))).resolves.toBe(sha(big));
    }, 30000);

    it('fails for a file that is not there', async () => {
      await expect(sha256OfFile(path.join(dir, 'gone'))).rejects.toThrow();
    });
  });

  describe('the checksum kept beside a part', () => {
    it('is written as <n>.sha256 and read back', async () => {
      await writePartChecksum(dir, 3, sha('three'));
      expect(fs.readFileSync(path.join(dir, '3.sha256'), 'utf8')).toBe(sha('three'));
      await expect(readPartChecksum(dir, 3)).resolves.toBe(sha('three'));
    });

    it('replaces an earlier one whole, and leaves no temporary file', async () => {
      await writePartChecksum(dir, 3, sha('one'));
      await writePartChecksum(dir, 3, sha('two'));
      expect(fs.readdirSync(dir)).toEqual(['3.sha256']);
      await expect(readPartChecksum(dir, 3)).resolves.toBe(sha('two'));
    });

    it('is not written when the value is not a checksum', async () => {
      await expect(writePartChecksum(dir, 3, 'nope')).rejects.toThrow();
      expect(fs.readdirSync(dir)).toEqual([]);
    });

    it('is null when the part has none (a page that sends no checksum)', async () => {
      await expect(readPartChecksum(dir, 5)).resolves.toBeNull();
    });

    it('fails when what is kept is not a checksum (never read as "no checksum")', async () => {
      fs.writeFileSync(path.join(dir, '4.sha256'), 'garbled');
      await expect(readPartChecksum(dir, 4)).rejects.toThrow(/not valid/);
    });

    it('is removed with removePartChecksum; removing one that is not there is fine', async () => {
      await writePartChecksum(dir, 2, sha('x'));
      await removePartChecksum(dir, 2);
      await removePartChecksum(dir, 2);
      expect(fs.readdirSync(dir)).toEqual([]);
    });
  });

  describe('listHeldParts still lists parts only', () => {
    it('leaves out checksum files and their temporary names', async () => {
      fs.writeFileSync(path.join(dir, '0'), 'aaaa');
      fs.writeFileSync(path.join(dir, '0.sha256'), sha('aaaa'));
      fs.writeFileSync(path.join(dir, '1.sha256.9f3a.tmp'), sha('b'));
      fs.writeFileSync(path.join(dir, '2.7c1e.part'), 'cc');
      expect(await listHeldParts(dir)).toEqual(new Map([[0, 4]]));
    });
  });
});

describe('last activity of an upload (D2)', () => {
  let dir: string;
  beforeEach(() => { dir = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-activity-')); });
  afterEach(() => fs.rmSync(dir, { recursive: true, force: true }));

  const file = (name: string, iso: string) => {
    fs.writeFileSync(path.join(dir, name), 'x');
    fs.utimesSync(path.join(dir, name), at(iso), at(iso));
  };

  it('is the newest part or checksum file', async () => {
    file('0', '2026-12-01T10:00:00Z');
    file('1', '2026-12-03T10:00:00Z');
    file('0.sha256', '2026-12-02T10:00:00Z');
    expect(await lastPartActivity(dir)).toBe(at('2026-12-03T10:00:00Z').getTime());
    file('1.sha256', '2026-12-04T08:30:00Z');
    expect(await lastPartActivity(dir)).toBe(at('2026-12-04T08:30:00Z').getTime());
  });

  it('is not moved by a part still arriving or cut off, or by anything else in the folder', async () => {
    file('0', '2026-12-01T10:00:00Z');
    file('1.ab12.part', '2026-12-09T10:00:00Z');
    file('2.sha256.ab12.tmp', '2026-12-09T10:00:00Z');
    file('notes', '2026-12-09T10:00:00Z');
    expect(await lastPartActivity(dir)).toBe(at('2026-12-01T10:00:00Z').getTime());
  });

  it('is the folder\'s own time when it holds no part', async () => {
    file('1.ab12.part', '2026-12-09T10:00:00Z');
    fs.utimesSync(dir, at('2026-12-05T12:00:00Z'), at('2026-12-05T12:00:00Z'));
    expect(await lastPartActivity(dir)).toBe(at('2026-12-05T12:00:00Z').getTime());
  });

  it('is null when the upload has no folder', async () => {
    expect(await lastPartActivity(path.join(dir, 'nothing-here'))).toBeNull();
  });
});

describe('retention (D2)', () => {
  it('is 7 days by default', () => {
    expect(DEFAULT_PARTS_RETENTION_DAYS).toBe(7);
    expect(partsRetentionDays(undefined)).toBe(7);
    expect(partsRetentionDays('')).toBe(7);
    expect(DAY_MS).toBe(24 * 3600 * 1000);
  });

  it('takes a number of days from the setting (text, as the environment gives it)', () => {
    expect(partsRetentionDays('3')).toBe(3);
    expect(partsRetentionDays('10')).toBe(10);
    expect(partsRetentionDays(14)).toBe(14);
    expect(partsRetentionDays('1.5')).toBe(1.5);
  });

  it('falls back to 7 for a value that is not a number of at least one day (never removes parts of a running upload)', () => {
    for (const bad of ['0', '-3', '0.5', 'x', 'Infinity', 'NaN', null]) expect(partsRetentionDays(bad)).toBe(7);
  });
});
