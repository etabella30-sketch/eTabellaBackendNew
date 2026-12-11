/**
 * Task 31 fix round 4 (Medium open item): the link fields of the fact EDIT routes, with the same case rule as create
 * (FACT_LINKS_SQL, fact-create.ts). The edit SPs rewrite a fact's links by nFSid alone:
 *  - realtime.et_factsheet_submit (factsheet/save): FMLinks from jFl `[{b, Linktype}]`, FMTasks from jTasks `[{t}]`,
 *    FMContact from jContacts `[{c}]` (jsonb_to_recordset; adds what is missing, deletes what is not listed);
 *  - realtime.et_fact_quick_update (fact/quickfactupdate on realtime-server and coreapi): FMContact from jContacts, a
 *    list of contact ids (jsonb_array_elements_text);
 *  - public.et_fact_update (coreapi fact/factupdate): FMContact from jC and FMTasks from jT (id lists), and a new FMLinks
 *    row for each jL entry `[nFMLid, nBundledetailid, jLinktype, highlights, jOTexts]` whose nFMLid is null.
 * The rule, run after the route's own edit right (bCanEdit) and before the SP:
 *  - a session assignee (not a platform admin, no active team row on the fact's case) may edit only their OWN fact that
 *    is shared with nobody, and may send no link field (B1 own work: a FACT on the session, nothing else); nor may the
 *    edit's share list (coreapi factupdate jU; factsheet/save jUsers with bIsUserUpdated) name anyone but the caller
 *    (fix round 5, R4-I2: et_fact_update replaces FMShared from jU, and the creator always has bCanReshare);
 *  - for everyone else, the ids the save would ADD (sent, minus the links the fact already has: the editors send their
 *    full lists) must be of the fact's case: documents through their section or their bundle's section, contacts by
 *    ContactMaster.nCaseid, tasks of the case and editable by the caller (platform admin, or an active member who
 *    created the task or is in TaskShared). One look-up of the fact (FACT_EDIT_TARGET_SQL), then FACT_LINKS_SQL only
 *    when something is added.
 * An unreadable list, an item of the wrong shape or an id that is not a uuid is refused (the SP would fail on it
 * part-way). Outcomes are DomainErrors: 'forbidden' on a refusal, 'unavailable' when a look-up failed.
 */
import { DomainError, isUuidText, RowQuery } from '@app/api-kernel';
import { FACT_LINKS_SQL, type FactCreateActor, type FactLinksRow } from './fact-create';

export const FACT_EDIT_REFUSED = 'You are not permitted to make this change to this fact';
export const FACT_EDIT_CHECK_FAILED = 'Could not check access to this fact';

/**
 * $1 the fact, $2 the caller. One row: the fact's case, whether the caller created it, is an active member of its case,
 * whether it is shared with anyone but its creator, and the document / task / contact ids it already links.
 */
export const FACT_EDIT_TARGET_SQL = `SELECT f."nCaseid"::text AS "nCaseid",
  (f."nUserid" = $2::uuid) AS "bOwner",
  EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nCaseid" = f."nCaseid" AND tr."nUserid" = $2::uuid AND tr."cStatus" = 'A') AS "bMember",
  EXISTS (SELECT 1 FROM "FMShared" s WHERE s."nFSid" = f."nFSid" AND s."nUserid" IS DISTINCT FROM f."nUserid") AS "bShared",
  ARRAY(SELECT l."nBundledetailid"::text FROM "FMLinks" l WHERE l."nFSid" = f."nFSid" AND l."nBundledetailid" IS NOT NULL) AS "jDocs",
  ARRAY(SELECT t."nTaskid"::text FROM "FMTasks" t WHERE t."nFSid" = f."nFSid" AND t."nTaskid" IS NOT NULL) AS "jTasks",
  ARRAY(SELECT c."nContactid"::text FROM "FMContact" c WHERE c."nFSid" = f."nFSid" AND c."nContactid" IS NOT NULL) AS "jContacts"
FROM "FactMaster" f WHERE f."nFSid" = $1::uuid`;

/** A row FACT_EDIT_TARGET_SQL answers with. */
export interface FactEditTargetRow {
  readonly nCaseid?: string | null;
  readonly bOwner?: boolean;
  readonly bMember?: boolean;
  readonly bShared?: boolean;
  readonly jDocs?: readonly string[] | null;
  readonly jTasks?: readonly string[] | null;
  readonly jContacts?: readonly string[] | null;
}

/** The ids an edit sends, per kind (distinct, lower-case). */
export interface FactEditLinks {
  readonly docs: readonly string[];
  readonly tasks: readonly string[];
  readonly contacts: readonly string[];
}

const INVALID = Symbol('invalid-links');
type Ids = string[] | typeof INVALID;

/** A list field as the SPs read it (`->>`: a JSON text or an array): [] when absent / empty text / null, else INVALID. */
function listOf(value: unknown): unknown[] | typeof INVALID {
  if (value === undefined || value === null || value === '') return [];
  let v: unknown = value;
  if (typeof v === 'string') {
    try {
      v = JSON.parse(v);
    } catch {
      return INVALID;
    }
  }
  if (v === null) return [];
  return Array.isArray(v) ? v : INVALID;
}

/** Distinct lower-case uuids; null / undefined items are skipped (the SP stores no id for them); anything else INVALID. */
function idsOf(items: readonly unknown[]): Ids {
  const out = new Set<string>();
  for (const item of items) {
    if (item === null || item === undefined) continue;
    if (!isUuidText(item)) return INVALID;
    out.add(item.toLowerCase());
  }
  return [...out];
}

/** `[{key: id}, ...]` (jsonb_to_recordset): every item an object, its `key` an id or null. */
function recordIds(value: unknown, key: string): Ids {
  const list = listOf(value);
  if (list === INVALID) return INVALID;
  const ids: unknown[] = [];
  for (const item of list) {
    if (item === null || typeof item !== 'object' || Array.isArray(item)) return INVALID;
    ids.push((item as Record<string, unknown>)[key]);
  }
  return idsOf(ids);
}

/** `[id, ...]` (jsonb_array_elements_text): every item an id or null. */
function textIds(value: unknown): Ids {
  const list = listOf(value);
  return list === INVALID ? INVALID : idsOf(list);
}

function links(docs: Ids, tasks: Ids, contacts: Ids): FactEditLinks | null {
  if (docs === INVALID || tasks === INVALID || contacts === INVALID) return null;
  return { docs, tasks, contacts };
}

/** factsheet/save (et_factsheet_submit): jFl `[{b}]`, jTasks `[{t}]`, jContacts `[{c}]`. null = unreadable. */
export function factsheetSaveLinks(body: { jFl?: unknown; jTasks?: unknown; jContacts?: unknown } | null | undefined): FactEditLinks | null {
  return links(recordIds(body?.jFl, 'b'), recordIds(body?.jTasks, 't'), recordIds(body?.jContacts, 'c'));
}

/** fact/quickfactupdate (et_fact_quick_update): jContacts, a list of contact ids. null = unreadable. */
export function quickUpdateLinks(body: { jContacts?: unknown } | null | undefined): FactEditLinks | null {
  return links([], [], textIds(body?.jContacts));
}

/**
 * coreapi fact/factupdate (et_fact_update): jC contacts and jT tasks (id lists); jL entries `[nFMLid, nBundledetailid,
 * ...]`, of which only those without an nFMLid write a link (the others keep the fact's own row as it is). null =
 * unreadable.
 */
export function factUpdateLinks(body: { jC?: unknown; jT?: unknown; jL?: unknown } | null | undefined): FactEditLinks | null {
  const entries = listOf(body?.jL);
  let docs: Ids = INVALID;
  if (entries !== INVALID) {
    const added: unknown[] = [];
    let ok = true;
    for (const entry of entries) {
      if (!Array.isArray(entry)) { ok = false; break; }
      if (entry[0] === null || entry[0] === undefined) added.push(entry[1]);
      else if (!isUuidText(entry[0])) { ok = false; break; }
    }
    docs = ok ? idsOf(added) : INVALID;
  }
  return links(docs, textIds(body?.jT), textIds(body?.jC));
}

/**
 * Task 31 fix round 5 (R4-I2): the share list an edit writes, for the assignee rule. coreapi fact/factupdate: jU, a
 * list of user ids (et_fact_update replaces FMShared with it through jsonb_array_elements_text). Absent = [] (the SP
 * then keeps no share). null = unreadable.
 */
export function factUpdateShares(body: { jU?: unknown } | null | undefined): string[] | null {
  const ids = textIds(body?.jU);
  return ids === INVALID ? null : ids;
}

/**
 * Task 31 fix round 5 (R4-I2): factsheet/save writes its jUsers (et_fact_insert_team) only with bIsUserUpdated, so
 * otherwise there is no share list (undefined). Items are user ids or `{ nUserid, ... }`; null = unreadable.
 */
export function factsheetSaveShares(body: { bIsUserUpdated?: unknown; jUsers?: unknown } | null | undefined): string[] | null | undefined {
  if (!body?.bIsUserUpdated) return undefined;
  const list = listOf(body.jUsers);
  if (list === INVALID) return null;
  const ids: unknown[] = [];
  for (const item of list) {
    if (item !== null && typeof item === 'object' && !Array.isArray(item)) ids.push((item as Record<string, unknown>).nUserid);
    else if (typeof item === 'string') ids.push(item);
    else if (item !== null && item !== undefined) return null;
  }
  for (const id of ids) if (!isUuidText(id)) return null;
  const out = idsOf(ids);
  return out === INVALID ? null : out;
}

const refused = (): DomainError => new DomainError('forbidden', FACT_EDIT_REFUSED);
const failed = (error: unknown): DomainError =>
  new DomainError('unavailable', FACT_EDIT_CHECK_FAILED, { error: (error as Error)?.message ?? String(error) });

/** The ids of `sent` the fact does not link yet. */
function added(sent: readonly string[], existing: readonly string[] | null | undefined): string[] {
  const have = new Set((existing ?? []).filter((id): id is string => typeof id === 'string').map((id) => id.toLowerCase()));
  return sent.filter((id) => !have.has(id));
}

/**
 * The edit rule above. `links` is what the route's reader made of the body (null = unreadable). Run it after the
 * route's edit right and before its SP; it throws DomainError 'forbidden' / 'unavailable'.
 */
export async function assertFactEditAllowed(
  db: RowQuery,
  caller: FactCreateActor | null | undefined,
  nFSid: unknown,
  links: FactEditLinks | null,
  shares?: readonly string[] | null,
): Promise<void> {
  if (!caller || !isUuidText(caller.userId) || !isUuidText(nFSid)) throw refused();
  if (links === null) throw refused();
  let rows: readonly FactEditTargetRow[];
  try {
    rows = await db.rows<FactEditTargetRow>(FACT_EDIT_TARGET_SQL, [nFSid, caller.userId]);
  } catch (error) {
    throw failed(error);
  }
  const row = rows[0];
  if (!row || !isUuidText(row.nCaseid)) throw refused();
  const admin = caller.isPlatformAdmin === true;
  if (!admin && row.bMember !== true) {
    // A session assignee: their own fact, shared with nobody, and no link field at all.
    if (row.bOwner !== true || row.bShared !== false) throw refused();
    if (links.docs.length || links.tasks.length || links.contacts.length) throw refused();
    // Fix round 5 (R4-I2): nor share it. A share list (undefined: the route writes none) may name only the caller.
    if (shares !== undefined) {
      const me = caller.userId.toLowerCase();
      if (shares === null || shares.some((id) => id.toLowerCase() !== me)) throw refused();
    }
    return;
  }
  const docs = added(links.docs, row.jDocs);
  const tasks = added(links.tasks, row.jTasks);
  const contacts = added(links.contacts, row.jContacts);
  if (!docs.length && !tasks.length && !contacts.length) return;
  let found: readonly FactLinksRow[];
  try {
    found = await db.rows<FactLinksRow>(FACT_LINKS_SQL, [row.nCaseid.toLowerCase(), caller.userId, docs, tasks, contacts, admin]);
  } catch (error) {
    throw failed(error);
  }
  const n = found[0];
  if (!n || Number(n.nDocs) !== docs.length || Number(n.nTasks) !== tasks.length || Number(n.nContacts) !== contacts.length) {
    throw refused();
  }
}
