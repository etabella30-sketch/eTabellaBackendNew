/**
 * Per-entry progress of a ZIP unpack (BT-2, big tests 2026-12-18).
 *
 * The unpack used to save its progress by writing the whole entry list into the Bull job after every entry
 * (job.update), two to three times per entry: about 15 MB per write at 50,000 entries, so unpacking slowed as
 * the ZIP grew. Now the whole list is written once, when the documents are created, and each entry's progress
 * is its own field in a Redis hash next to the job: one small write per step, as durable as before.
 * On a retry the saved entries are laid over the job's list before the resume check.
 */
export const ZIP_ENTRY_TTL_SECONDS = 30 * 24 * 3600;

export interface EntryProgressClient {
  hset(key: string, field: string, value: string): Promise<unknown>;
  hgetall(key: string): Promise<Record<string, string> | null | undefined>;
  expire(key: string, seconds: number): Promise<unknown>;
  del(key: string): Promise<unknown>;
}

export interface EntryProgressStore {
  client: EntryProgressClient;
  key: string;
  expirySet: boolean;
}

export function entryProgressKey(jobKey: string): string {
  return `${jobKey}:zip-entries`;
}

/** The job's own Redis client and a key beside the job; null when the job has none (then the whole list is saved). */
export function entryProgressStore(job: any): EntryProgressStore | null {
  const client = job?.queue?.client;
  const toKey = job?.queue?.toKey;
  if (!client || typeof toKey !== 'function' || job?.id === undefined || job?.id === null) return null;
  for (const method of ['hset', 'hgetall', 'expire', 'del']) {
    if (typeof client[method] !== 'function') return null;
  }
  return { client, key: entryProgressKey(toKey.call(job.queue, String(job.id))), expirySet: false };
}

function fieldOf(item: any): string | null {
  const id = item?.nBundledetailid;
  return id ? String(id) : null;
}

/** Saves one entry as it is now. False (nothing written) for an entry without a document id. */
export async function saveEntryProgress(store: EntryProgressStore, item: any): Promise<boolean> {
  const field = fieldOf(item);
  if (!field) return false;
  await store.client.hset(store.key, field, JSON.stringify(item));
  if (!store.expirySet) {
    await store.client.expire(store.key, ZIP_ENTRY_TTL_SECONDS);
    store.expirySet = true;
  }
  return true;
}

/** The job's list with each saved entry replaced by its newer progress; unreadable or foreign progress is ignored. */
export async function overlayEntryProgress(store: EntryProgressStore, items: any[]): Promise<any[]> {
  const saved = (await store.client.hgetall(store.key)) || {};
  if (!Object.keys(saved).length) return items;
  return items.map(item => {
    const field = fieldOf(item);
    const raw = field ? saved[field] : undefined;
    if (!raw) return item;
    try {
      const parsed = JSON.parse(raw);
      return parsed && fieldOf(parsed) === field ? parsed : item;
    } catch {
      return item;
    }
  });
}

/** Removes the progress (a finished or newly started unpack). Never throws. */
export async function clearEntryProgress(store: EntryProgressStore | null): Promise<void> {
  if (!store) return;
  try {
    await store.client.del(store.key);
    store.expirySet = false;
  } catch {
    // the key expires on its own
  }
}
