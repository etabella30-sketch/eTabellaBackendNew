/**
 * Where a new fact may go: the create rule of fact/insertfact, fact/insertquickfact and their /v2 on coreapi and
 * realtime-server, once (Phase 7b of the shared-libraries plan, 2026-10-06; before it the two hosts carried
 * coreapi fact-access.ts FACT_CREATE_ACCESS_SQL and realtime-server fact-create-gate.ts FACT_CREATE_TARGET_SQL,
 * the same rule in two spellings). realtime.et_fact_insert stores the client's nCaseid, nBDid and nSesid as given,
 * so each is checked against the case before any write:
 *  - the case: $1 when the request names one, else the document's own case (through its section, or its bundle's section
 *    when it has none: Task 31 fix round 4, M7, the FACT_LINKS_SQL rule), which is how
 *    public.et_fact_insert derived it for the v1 routes; it must exist;
 *  - the caller ($2, the verified Caller, never a request value): an active member of that case (a TeamRelation
 *    row with cStatus 'A'; coreapi permission/usermanage sets another value), or a platform admin;
 *  - the document ($3, when sent): in that case;
 *  - the session ($4, when sent, a transcript fact): in that case, not deleted, and (host option) visible to the
 *    caller under the session rule.
 * A request value `nMasterid`, when present, must be the caller (R4): a client cannot create a fact as someone else.
 * Task 31 fix round 2 (fix1-M1): a person who is not an active member may still create their OWN fact on a session they
 * are assigned to (B1 own work): the request names that session ($4), "bAssignedSession" is a live, marked
 * ("bAssigned", 2026-12-07a) RSessionDetail row of the caller there, and the fact is shared with nobody (no jUsers, no
 * private analysis group). Anything else from a non-member stays refused.
 * Task 31 fix round 3 (I3): that exception is opt-in (`allowSessionAssignee`), set only by the fact-create routes
 * (realtime-server insertquickfact, insertfact, livecapture-context, captureline). Every other caller of this rule (the
 * DocLink create gates, coreapi fact / weblink / doclink) stays member-only.
 * Task 31 fix round 3 (I4 + out of scope 1): the link fields the fact-create SPs write unchecked:
 *  - an assignee sends none of them (jFl, jTasks, jContacts non-empty, or nBDid): own FACT on the session, nothing else;
 *  - for every caller, members and platform admins included, each jFl document (FMLinks, through its section or its
 *    bundle's section) and each jContacts contact (ContactMaster.nCaseid) must be of the fact's case, and each jTasks
 *    task must be of that case and editable by the caller (coreapi task-access.ts `edit`: platform admin, or an active
 *    member of the task's case who created it or is assigned to it). One look-up (FACT_LINKS_SQL), only when a link is
 *    sent; an unreadable list or an id that is not a uuid is refused without it.
 *
 * Outcomes are DomainErrors the host envelope renders as its old statuses: 'forbidden' (403) on any refusal,
 * 'unavailable' (500) when the lookup failed. Ids that are present but not uuids are refused before the query (they
 * match no row), so a cast error is never read as a fault.
 */
import { DomainError, isUuidText, RowQuery } from '@app/api-kernel';

export const FACT_CREATE_REFUSED = 'You are not permitted to add facts to this case';
export const FACT_CREATE_CHECK_FAILED = 'Could not check access to this case';

/**
 * $1 nCaseid (nullable), $2 caller, $3 nBDid (nullable), $4 nSesid (nullable). One row: the resolved case and the
 * four tests. `bMember` is the active-membership test alone; the platform-admin exemption is applied in code.
 */
export const FACT_CREATE_TARGET_SQL = `WITH target AS (
  SELECT COALESCE($1::uuid, (
    SELECT s."nCaseid" FROM "BundleDetail" bd LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = bd."nBundleid"
      JOIN "SectionMaster" s ON s."nSectionid" = COALESCE(bd."nSectionid", bm."nSectionid")
     WHERE bd."nBundledetailid" = $3::uuid LIMIT 1)) AS "nCaseid")
SELECT t."nCaseid"::text AS "nCaseid",
  EXISTS (SELECT 1 FROM "CaseMaster" c WHERE c."nCaseid" = t."nCaseid") AS "bCase",
  EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nCaseid" = t."nCaseid" AND tr."nUserid" = $2::uuid AND tr."cStatus" = 'A') AS "bMember",
  ($3::uuid IS NULL OR EXISTS (
    SELECT 1 FROM "BundleDetail" bd LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = bd."nBundleid"
      JOIN "SectionMaster" s ON s."nSectionid" = COALESCE(bd."nSectionid", bm."nSectionid")
     WHERE bd."nBundledetailid" = $3::uuid AND s."nCaseid" = t."nCaseid")) AS "bDocInCase",
  ($4::uuid IS NULL OR EXISTS (
    SELECT 1 FROM "RSessionMaster" r
     WHERE r."nSesid" = $4::uuid AND r."nCaseid" = t."nCaseid" AND r."dDelDt" IS NULL)) AS "bSessionInCase",
  ($4::uuid IS NOT NULL AND EXISTS (SELECT 1 FROM "RSessionMaster" r JOIN "RSessionDetail" d ON d."nSesid" = r."nSesid"
     WHERE r."nSesid" = $4::uuid AND r."nCaseid" = t."nCaseid" AND r."dDelDt" IS NULL
       AND d."nUserid" = $2::uuid AND d."dDelDt" IS NULL AND d."bAssigned" IS TRUE)) AS "bAssignedSession"
FROM target t`;

/**
 * Task 31 fix round 3 (I4 + out of scope 1). $1 the fact's case, $2 the caller, $3 document ids, $4 task ids, $5 contact
 * ids (uuid[], distinct), $6 platform admin. One row: how many of each list are of that case (tasks: and editable).
 */
export const FACT_LINKS_SQL = `SELECT
  (SELECT count(DISTINCT b."nBundledetailid") FROM "BundleDetail" b LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = b."nBundleid"
     JOIN "SectionMaster" s ON s."nSectionid" = COALESCE(b."nSectionid", bm."nSectionid")
    WHERE b."nBundledetailid" = ANY($3::uuid[]) AND s."nCaseid" = $1::uuid)::int AS "nDocs",
  (SELECT count(DISTINCT t."nTaskid") FROM "TaskMaster" t
    WHERE t."nTaskid" = ANY($4::uuid[]) AND t."nCaseid" = $1::uuid
      AND ($6::boolean OR (EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nCaseid" = t."nCaseid" AND tr."nUserid" = $2::uuid AND tr."cStatus" = 'A')
        AND (t."nUserid" = $2::uuid OR EXISTS (SELECT 1 FROM "TaskShared" ts WHERE ts."nTaskid" = t."nTaskid" AND ts."nUserid" = $2::uuid)))))::int AS "nTasks",
  (SELECT count(DISTINCT c."nContactid") FROM "ContactMaster" c
    WHERE c."nContactid" = ANY($5::uuid[]) AND c."nCaseid" = $1::uuid)::int AS "nContacts"`;

/** A row FACT_LINKS_SQL answers with. */
export interface FactLinksRow {
  readonly nDocs?: number;
  readonly nTasks?: number;
  readonly nContacts?: number;
}

/** A row FACT_CREATE_TARGET_SQL answers with. */
export interface FactCreateTargetRow {
  readonly nCaseid?: string | null;
  readonly bCase?: boolean;
  readonly bMember?: boolean;
  readonly bDocInCase?: boolean;
  readonly bSessionInCase?: boolean;
  /** Task 31 fix round 2 (fix1-M1): the caller holds a live, marked assignment to the named session ($4) of that case. */
  readonly bAssignedSession?: boolean;
}

/** The fields of an insertfact / insertquickfact body the rule reads (any host DTO). */
export interface FactCreateTarget {
  readonly nMasterid?: unknown;
  readonly nCaseid?: unknown;
  readonly nBDid?: unknown;
  readonly nSesid?: unknown;
  /** Share fields: an assignee (no active team row) may not share (fix1-M1). */
  readonly jUsers?: unknown;
  readonly nPrivateGroupid?: unknown;
  readonly jPrivateGroupids?: unknown;
  /** Link fields (Task 31 fix round 3, I4): documents [[nBundledetailid, ...], ...], task ids, contact ids. */
  readonly jFl?: unknown;
  readonly jTasks?: unknown;
  readonly jContacts?: unknown;
}

/** The two facts about the actor the rule needs (a subset of the kernel Caller). */
export interface FactCreateActor {
  readonly userId: string;
  readonly isPlatformAdmin: boolean;
}

export interface FactCreateOptions {
  /** The host's session-visibility rule (realtime-server callerCanSeeSession); asked only when a session is named. */
  readonly sessionVisible?: (nSesid: string) => Promise<boolean>;
  /**
   * Task 31 fix round 3 (I3): let a session assignee (no active team row) create their own, unshared fact on the named
   * session (fix1-M1). Only the fact-create routes set it; without it the rule is member-only.
   */
  readonly allowSessionAssignee?: boolean;
}

/** The target as the rule resolved it: the case the fact will be stored under. */
export interface FactCreateResolved {
  readonly nCaseid: string;
}

const INVALID = Symbol('invalid-id');

/** An optional id as the SP reads it (NULLIF(x, '')): null when absent, the uuid, or INVALID. */
function optionalId(value: unknown): string | null | typeof INVALID {
  if (value === undefined || value === null || value === '') return null;
  return isUuidText(value) ? value : INVALID;
}

const refused = (): DomainError => new DomainError('forbidden', FACT_CREATE_REFUSED);

/** Does the body share the new fact with anyone (a share list or a private analysis group)? Unreadable counts as yes. */
function sharesWithAnyone(body: FactCreateTarget | null | undefined): boolean {
  const filled = (v: unknown): boolean => {
    if (v === undefined || v === null || v === '') return false;
    if (Array.isArray(v)) return v.length > 0;
    if (typeof v === 'string') {
      try {
        const parsed = JSON.parse(v);
        return Array.isArray(parsed) ? parsed.length > 0 : parsed !== null && parsed !== '';
      } catch {
        return true;
      }
    }
    return true;
  };
  return filled(body?.jUsers) || filled(body?.nPrivateGroupid) || filled(body?.jPrivateGroupids);
}

/** A list field as the SPs read it (a JSON text or an array): null when absent / empty text, else the list, or INVALID. */
function listOf(value: unknown): unknown[] | null | typeof INVALID {
  if (value === undefined || value === null || value === '') return null;
  let v: unknown = value;
  if (typeof v === 'string') {
    try {
      v = JSON.parse(v);
    } catch {
      return INVALID;
    }
  }
  if (v === null) return null;
  return Array.isArray(v) ? v : INVALID;
}

/** Distinct lower-case uuids of a list of ids, or INVALID when any item is not a uuid. */
function idList(items: readonly unknown[]): string[] | typeof INVALID {
  const out = new Set<string>();
  for (const item of items) {
    if (!isUuidText(item)) return INVALID;
    out.add(item.toLowerCase());
  }
  return [...out];
}

interface FactLinks {
  readonly docs: string[];
  readonly tasks: string[];
  readonly contacts: string[];
}

/**
 * The ids the link SPs would write: jFl's first item of each entry (et_fact_insert_links stores (i->>0)::uuid; a null
 * first item stores no document), jTasks and jContacts as uuid lists. INVALID when a list is unreadable or an id is not a
 * uuid (the SP would fail on it part-way).
 */
function factLinks(body: FactCreateTarget | null | undefined): FactLinks | typeof INVALID {
  const fl = listOf(body?.jFl);
  const tasks = listOf(body?.jTasks);
  const contacts = listOf(body?.jContacts);
  if (fl === INVALID || tasks === INVALID || contacts === INVALID) return INVALID;
  const firsts: unknown[] = [];
  for (const entry of fl ?? []) {
    if (!Array.isArray(entry)) return INVALID;
    if (entry[0] !== null && entry[0] !== undefined) firsts.push(entry[0]);
  }
  const docs = idList(firsts);
  const taskIds = idList(tasks ?? []);
  const contactIds = idList(contacts ?? []);
  if (docs === INVALID || taskIds === INVALID || contactIds === INVALID) return INVALID;
  return { docs, tasks: taskIds, contacts: contactIds };
}

/** Does the body send any link field (the assignee path sends none)? Unreadable counts as yes. */
function linksAnything(body: FactCreateTarget | null | undefined, nBDid: string | null): boolean {
  if (nBDid !== null) return true;
  for (const v of [body?.jFl, body?.jTasks, body?.jContacts]) {
    const list = listOf(v);
    if (list === INVALID || (list !== null && list.length > 0)) return true;
  }
  return false;
}

/**
 * Resolves and checks where the fact may go; answers the case id (lower-cased) so a v1 caller that named only the
 * document can hand realtime.et_fact_insert the case it must store. Throws DomainError 'forbidden' on any refusal
 * and 'unavailable' when the lookup failed.
 */
export async function resolveFactCreateTarget(
  db: RowQuery,
  caller: FactCreateActor | null | undefined,
  body: FactCreateTarget | null | undefined,
  opts: FactCreateOptions = {},
): Promise<FactCreateResolved> {
  if (!caller || !isUuidText(caller.userId)) throw refused();
  const nMasterid = body?.nMasterid;
  if (nMasterid !== undefined && nMasterid !== null && nMasterid !== ''
    && (typeof nMasterid !== 'string' || nMasterid.toLowerCase() !== caller.userId.toLowerCase())) {
    throw refused();
  }
  const nCaseid = optionalId(body?.nCaseid);
  const nBDid = optionalId(body?.nBDid);
  const nSesid = optionalId(body?.nSesid);
  if (nCaseid === INVALID || nBDid === INVALID || nSesid === INVALID) throw refused();
  // Without a case and without a document there is nothing to resolve the case from.
  if (nCaseid === null && nBDid === null) throw refused();

  let rows: readonly FactCreateTargetRow[];
  try {
    rows = await db.rows<FactCreateTargetRow>(FACT_CREATE_TARGET_SQL, [nCaseid, caller.userId, nBDid, nSesid]);
  } catch (error) {
    throw new DomainError('unavailable', FACT_CREATE_CHECK_FAILED, { error: (error as Error)?.message ?? String(error) });
  }
  const row = rows[0];
  if (!row || row.bCase !== true || row.bDocInCase !== true || row.bSessionInCase !== true) throw refused();
  if (caller.isPlatformAdmin !== true && row.bMember !== true) {
    // fix1-M1: the session assignee's own, unshared fact on that session; nothing else.
    if (opts.allowSessionAssignee !== true || nSesid === null || row.bAssignedSession !== true || sharesWithAnyone(body)) throw refused();
    // I4: own FACT on the session and nothing else: no document, task, contact or document link.
    if (linksAnything(body, nBDid)) throw refused();
  }
  if (nSesid !== null && opts.sessionVisible && !(await opts.sessionVisible(nSesid))) throw refused();
  // The case the fact is stored under: the row's resolved one, else the one the request named (a host fake may
  // answer the four tests without echoing the case).
  const resolved = isUuidText(row.nCaseid) ? row.nCaseid : nCaseid;
  if (!isUuidText(resolved)) throw refused();
  const nCase = resolved.toLowerCase();
  // I4 + out of scope 1: every caller's links must be of that case (tasks: editable by the caller).
  const links = factLinks(body);
  if (links === INVALID) throw refused();
  if (links.docs.length || links.tasks.length || links.contacts.length) {
    let found: readonly FactLinksRow[];
    try {
      found = await db.rows<FactLinksRow>(FACT_LINKS_SQL, [nCase, caller.userId, links.docs, links.tasks, links.contacts, caller.isPlatformAdmin === true]);
    } catch (error) {
      throw new DomainError('unavailable', FACT_CREATE_CHECK_FAILED, { error: (error as Error)?.message ?? String(error) });
    }
    const n = found[0];
    if (!n || Number(n.nDocs) !== links.docs.length || Number(n.nTasks) !== links.tasks.length || Number(n.nContacts) !== links.contacts.length) {
      throw refused();
    }
  }
  return { nCaseid: nCase };
}

/** The create gate: resolveFactCreateTarget for callers that only need the yes / no. */
export async function assertCanCreateFact(
  db: RowQuery,
  caller: FactCreateActor | null | undefined,
  body: FactCreateTarget | null | undefined,
  opts: FactCreateOptions = {},
): Promise<void> {
  await resolveFactCreateTarget(db, caller, body, opts);
}
