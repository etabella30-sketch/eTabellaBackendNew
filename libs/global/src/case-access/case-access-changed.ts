/**
 * Task 24: "someone's access to a case may have changed, look again". Sent on Kafka after a write that can end access
 * (team row inactive / removed, session assignment removed, access limit set); realtime-server and socket-app consume it
 * (each with its own consumer group, so both get it) and RE-CHECK the named users' open sockets against the database
 * rule. The message never decides an eviction by itself: a forged or garbled one can at most cause a re-check. A lost
 * one is covered by each server's periodic re-check (60 s).
 */

export const CASE_ACCESS_CHANGED_TOPIC = 'CASE-ACCESS-CHANGED';

/** `userIds` empty = every user (a role, a team or a whole case changed). Ids are lower case. */
export interface CaseAccessChanged {
  readonly nCaseid: string | null;
  readonly userIds: readonly string[];
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const uuidOrNull = (v: unknown): string | null => (typeof v === 'string' && UUID_RE.test(v.trim()) ? v.trim().toLowerCase() : null);

/** At most this many ids travel in one message; more than that is sent as "everyone" (a re-check of all sockets). */
export const CASE_ACCESS_CHANGED_MAX_USERS = 500;

function userList(raw: unknown): string[] | null {
  if (!Array.isArray(raw)) return [];
  const ids = new Set<string>();
  for (const v of raw) {
    const id = uuidOrNull(v);
    if (id) ids.add(id);
  }
  if (ids.size > CASE_ACCESS_CHANGED_MAX_USERS) return null;
  return Array.from(ids);
}

/** The message to send. Non-uuid ids are dropped; a list that ends up empty means everyone. */
export function caseAccessChangedMessage(nCaseid: unknown, userIds: readonly unknown[] = []): CaseAccessChanged {
  return { nCaseid: uuidOrNull(nCaseid), userIds: userList(userIds) ?? [] };
}

/**
 * The message as a consumer reads it, or null when it is not one (then nothing is re-checked: the periodic pass covers
 * it). Accepts the object itself or Nest's `{ value }` wrapping.
 */
export function readCaseAccessChanged(payload: unknown): CaseAccessChanged | null {
  const raw: any = payload && typeof payload === 'object' && 'value' in (payload as any) && !('userIds' in (payload as any))
    ? (payload as any).value : payload;
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
  const users = userList(raw.userIds);
  return { nCaseid: uuidOrNull(raw.nCaseid), userIds: users ?? [] };
}

export interface CaseAccessChangedSender {
  sendMessage(topic: string, data: any): Promise<unknown> | unknown;
}

/**
 * Sends the message and never throws or rejects: the write it follows has already succeeded, and the periodic re-check
 * is the guarantee. Without a sender (a module without Kafka) nothing is sent.
 */
export async function announceCaseAccessChanged(
  kafka: CaseAccessChangedSender | null | undefined,
  nCaseid: unknown,
  userIds: readonly unknown[] = [],
  log?: { warn(msg: string): unknown },
): Promise<boolean> {
  if (!kafka || typeof kafka.sendMessage !== 'function') return false;
  try {
    await kafka.sendMessage(CASE_ACCESS_CHANGED_TOPIC, caseAccessChangedMessage(nCaseid, userIds));
    return true;
  } catch (err: any) {
    try {
      log?.warn(`[case-access-changed] not sent (the periodic re-check covers it): ${typeof err?.message === 'string' ? err.message : 'error'}`);
    } catch { /* logging never fails the caller */ }
    return false;
  }
}
