import {
  ZIP_ENTRY_TTL_SECONDS, entryProgressKey, entryProgressStore, overlayEntryProgress, saveEntryProgress,
} from './zip-entry-checkpoint';

function fakeRedis() {
  const hashes = new Map<string, Map<string, string>>();
  return {
    hashes,
    hset: jest.fn(async (key: string, field: string, value: string) => {
      if (!hashes.has(key)) hashes.set(key, new Map());
      hashes.get(key)!.set(field, value);
      return 1;
    }),
    hgetall: jest.fn(async (key: string) => Object.fromEntries(hashes.get(key) ?? [])),
    expire: jest.fn(async () => 1),
    del: jest.fn(async (key: string) => (hashes.delete(key) ? 1 : 0)),
  };
}

const A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

describe('ZIP per-entry progress (BT-2)', () => {
  describe('entryProgressStore', () => {
    it('uses the Redis client of the job\'s queue and a key next to the job', () => {
      const client = fakeRedis();
      const job: any = { id: 42, queue: { client, toKey: (id: string) => `bull:unzip-process:${id}` } };
      const store = entryProgressStore(job);
      expect(store?.client).toBe(client);
      expect(store?.key).toBe('bull:unzip-process:42:zip-entries');
      expect(entryProgressKey('bull:unzip-process:42')).toBe('bull:unzip-process:42:zip-entries');
    });

    it('is absent for a job without a usable queue client (the whole-list save is used then)', () => {
      expect(entryProgressStore({} as any)).toBeNull();
      expect(entryProgressStore({ id: 1, queue: {} } as any)).toBeNull();
      expect(entryProgressStore({ id: 1, queue: { client: { hset: 1 }, toKey: () => 'k' } } as any)).toBeNull();
      expect(entryProgressStore(undefined as any)).toBeNull();
    });
  });

  describe('saveEntryProgress', () => {
    it('writes one small field per entry, keyed by its document id, and sets an expiry once', async () => {
      const client = fakeRedis();
      const store = { client, key: 'k', expirySet: false };
      await saveEntryProgress(store, { nBundledetailid: A, path: 'a.pdf', _zipComplete: true });
      await saveEntryProgress(store, { nBundledetailid: B, path: 'b.pdf' });
      expect(client.hset).toHaveBeenCalledTimes(2);
      expect(JSON.parse(client.hashes.get('k')!.get(A)!)).toEqual({ nBundledetailid: A, path: 'a.pdf', _zipComplete: true });
      expect(client.expire).toHaveBeenCalledTimes(1);
      expect(client.expire).toHaveBeenCalledWith('k', ZIP_ENTRY_TTL_SECONDS);
    });

    it('stores the entry as it was when saved, not as it changes later', async () => {
      const client = fakeRedis();
      const item: any = { nBundledetailid: A, path: 'a.pdf' };
      const store = { client, key: 'k', expirySet: false };
      await saveEntryProgress(store, item);
      item._zipComplete = true;
      expect(JSON.parse(client.hashes.get('k')!.get(A)!)._zipComplete).toBeUndefined();
    });

    it('returns false (and writes nothing) for an entry without a document id', async () => {
      const client = fakeRedis();
      const store = { client, key: 'k', expirySet: false };
      await expect(saveEntryProgress(store, { path: 'skipped.pdf' })).resolves.toBe(false);
      expect(client.hset).not.toHaveBeenCalled();
    });

    it('rejects when Redis refuses the write, so the entry fails as before', async () => {
      const client = fakeRedis();
      client.hset.mockRejectedValueOnce(new Error('Redis down'));
      await expect(saveEntryProgress({ client, key: 'k', expirySet: false }, { nBundledetailid: A })).rejects.toThrow('Redis down');
    });
  });

  describe('overlayEntryProgress', () => {
    it('replaces each saved entry with its newer progress and keeps the order', async () => {
      const client = fakeRedis();
      const store = { client, key: 'k', expirySet: false };
      await saveEntryProgress(store, { nBundledetailid: B, path: 'b.pdf', _zipComplete: true, cSavepath: 'doc/x.pdf' });
      const items = [{ nBundledetailid: A, path: 'a.pdf' }, { nBundledetailid: B, path: 'b.pdf', cSavepath: 'doc/x.docx' }];
      const merged = await overlayEntryProgress(store, items);
      expect(merged).toEqual([
        { nBundledetailid: A, path: 'a.pdf' },
        { nBundledetailid: B, path: 'b.pdf', _zipComplete: true, cSavepath: 'doc/x.pdf' },
      ]);
    });

    it('ignores unreadable progress and progress whose id does not match its field', async () => {
      const client = fakeRedis();
      client.hashes.set('k', new Map([[A, '{not json'], [B, JSON.stringify({ nBundledetailid: A, _zipComplete: true })]]));
      const items = [{ nBundledetailid: A }, { nBundledetailid: B }];
      await expect(overlayEntryProgress({ client, key: 'k', expirySet: false }, items)).resolves.toEqual(items);
    });

    it('leaves entries without a document id and an empty store untouched', async () => {
      const client = fakeRedis();
      const items = [{ path: 'skipped.pdf', cDuplicate: 'skipped' }, { nBundledetailid: A }];
      await expect(overlayEntryProgress({ client, key: 'k', expirySet: false }, items)).resolves.toEqual(items);
    });
  });
});
