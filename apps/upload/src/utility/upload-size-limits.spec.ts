import {
  DEFAULT_MAX_FILE_BYTES, DEFAULT_MAX_PART_BYTES, DEFAULT_MIN_FREE_BYTES, DiskSpaceGuard, GIB, MIB, PAGE_PART_BYTES, chunkPartMulterLimits,
  formatLimit, readUploadSizeLimits, sizeWords,
} from './upload-size-limits';

const env = (values: Record<string, string> = {}) => (key: string) => values[key];

describe('upload size limits (BT-6)', () => {
  describe('readUploadSizeLimits', () => {
    it('defaults to 20 GB a file, 16 MB a part, the parts a 20 GB file has at the page\'s 8 MB, and 10 GB kept free', () => {
      expect(readUploadSizeLimits(env())).toEqual({
        maxFileBytes: 21_474_836_480, maxPartBytes: 16 * MIB, maxParts: 2_560, minFreeBytes: 10 * GIB,
      });
      expect(DEFAULT_MAX_FILE_BYTES).toBe(20 * GIB);
      expect(DEFAULT_MAX_PART_BYTES).toBe(2 * PAGE_PART_BYTES);
      expect(DEFAULT_MIN_FREE_BYTES).toBe(10 * GIB);
    });

    it('takes each limit from the settings when it is a whole number above 0', () => {
      expect(readUploadSizeLimits(env({
        UPLOAD_MAX_FILE_BYTES: '1000', UPLOAD_MAX_PART_BYTES: '100', UPLOAD_MAX_PARTS: '12', UPLOAD_MIN_FREE_BYTES: '0',
      }))).toEqual({ maxFileBytes: 1000, maxPartBytes: 100, maxParts: 12, minFreeBytes: 0 });
    });

    it('works the number of parts out from the file limit when it is not set', () => {
      expect(readUploadSizeLimits(env({ UPLOAD_MAX_FILE_BYTES: String(10 * GIB) })).maxParts).toBe(1_280);
      expect(readUploadSizeLimits(env({ UPLOAD_MAX_FILE_BYTES: '1' })).maxParts).toBe(1);
    });

    it('ignores values that are not whole numbers, below 0 or too large', () => {
      expect(readUploadSizeLimits(env({
        UPLOAD_MAX_FILE_BYTES: 'twenty', UPLOAD_MAX_PART_BYTES: '-5', UPLOAD_MAX_PARTS: '2.5', UPLOAD_MIN_FREE_BYTES: '1e999',
      }))).toEqual(readUploadSizeLimits(env()));
      expect(readUploadSizeLimits(env({ UPLOAD_MAX_FILE_BYTES: '0' })).maxFileBytes).toBe(DEFAULT_MAX_FILE_BYTES);
    });
  });

  describe('words', () => {
    it('says the limits the way the page does', () => {
      const limits = readUploadSizeLimits(env());
      expect(formatLimit(20 * GIB)).toBe('20 GB');
      expect(formatLimit(16 * MIB)).toBe('16 MB');
      expect(formatLimit(1500)).toBe('1,500 bytes');
      expect(sizeWords.file(limits)).toBe('Larger than the 20 GB limit set by your administrator.');
      expect(sizeWords.parts(limits)).toBe('This file has more parts than the 20 GB limit allows.');
      expect(sizeWords.part(limits)).toBe('A part of this file is larger than 16 MB.');
      expect(sizeWords.disk).toBe('The server is short of disk space. Try again later.');
    });
  });

  describe('DiskSpaceGuard', () => {
    it('has room while the free space stays at or above the amount to keep free', async () => {
      const guard = new DiskSpaceGuard(async () => 50);
      await expect(guard.hasRoom('d', 50)).resolves.toBe(true);
      await expect(guard.hasRoom('d', 51)).resolves.toBe(false);
      await expect(guard.hasRoom('d', 30, 25)).resolves.toBe(false); // 30 kept free + 25 still to write
    });

    it('reads the disk at most once in its interval, then again', async () => {
      let clock = 0;
      const free = jest.fn(async () => 100);
      const guard = new DiskSpaceGuard(free, () => clock, 5_000);
      await guard.hasRoom('d', 1);
      clock = 4_999;
      await guard.hasRoom('d', 1);
      expect(free).toHaveBeenCalledTimes(1);
      clock = 5_000;
      await guard.hasRoom('d', 1);
      expect(free).toHaveBeenCalledTimes(2);
    });

    it('lets uploads go on when the disk cannot be read, and says so', async () => {
      const onError = jest.fn();
      const guard = new DiskSpaceGuard(async () => { throw new Error('no statfs'); }, Date.now, 5_000, onError);
      await expect(guard.hasRoom('d', 1)).resolves.toBe(true);
      expect(onError).toHaveBeenCalled();
    });

    it('always has room when nothing is to be kept free', async () => {
      const free = jest.fn(async () => 0);
      await expect(new DiskSpaceGuard(free).hasRoom('d', 0)).resolves.toBe(true);
      expect(free).not.toHaveBeenCalled();
    });
  });
});

describe('chunkPartMulterLimits (BT-6)', () => {
  it('caps a part one byte over the part limit (busboy cuts a file of exactly fileSize), read at each request', () => {
    let setting: string | undefined;
    const limits = chunkPartMulterLimits(key => (key === 'UPLOAD_MAX_PART_BYTES' ? setting : undefined));
    expect(limits.fileSize).toBe(DEFAULT_MAX_PART_BYTES + 1);
    setting = '100';
    expect(limits.fileSize).toBe(101);
  });

  it('keeps the getter when the options are spread, as FileInterceptor does', () => {
    const options = { limits: chunkPartMulterLimits(() => '7') };
    expect({ ...{}, ...options }.limits.fileSize).toBe(8);
  });
});
