import { isUuidText } from '@app/api-kernel';
import { requestedPrivateGroups } from '../../db/pg/private-group-save';
import { READER, ReaderKey } from './reader-keys';

/**
 * Reader and analysis card (front-end plan 2026-12-11-reader-and-analysis-card, owner decision D1 (a)): the plans that
 * say which card keys a write (or the DocLink reads) asks, and which objects name the case the keys are checked in. Each
 * app keeps its own route table built from these (realtime-server middleware/reader-card.routes.ts, coreapi
 * modules/reader-card/reader-card.routes.ts); reader-card-check.ts runs a plan, finds the case of every object it
 * names, and checks the keys in each of those cases (readerMemberKeyRefusal).
 *
 * A plan answers one of:
 *  - { keys, caseIds, refs }: the keys; the cases named directly (nCaseid, a stored fact's case); the objects whose case
 *    the middleware looks up;
 *  - 'invalid': an id or list the plan cannot read (fails closed: the request is refused, never let through unchecked);
 *  - 'none': the object the route acts on does not exist, so there is nothing to act on and nothing to check;
 *  - 'down': a stored row could not be read (the request is refused as not checked).
 *
 * Ids are read the way the DTOs read them (IsItUUID): absent, null, '', 'null', 'undefined' and '0' are no id.
 */

export type ReaderRefKind = 'claim' | 'issue' | 'session' | 'quickMark' | 'issueDetail' | 'document' | 'docLink' | 'fact' | 'comment';
export interface ReaderRef {
    readonly kind: ReaderRefKind;
    readonly ids: string[];
}
export interface ReaderPlan {
    readonly keys: ReaderKey[];
    readonly caseIds: string[];
    readonly refs: ReaderRef[];
}
export type ReaderPlanResult = ReaderPlan | 'invalid' | 'none' | 'down';

/** A stored fact as the plans compare it: its case, type, owner, links, statuses and Private Analysis Groups. */
export interface StoredFact {
    readonly nCaseid: string | null;
    readonly cFType: string;
    /** The caller created it (a convert only converts the caller's own QFact). */
    readonly owner?: boolean;
    readonly docs: readonly string[];
    readonly tasks: readonly string[];
    readonly contacts: readonly string[];
    /** FactDetail.nStatus of its rows (dispute status); null = none set. */
    readonly statuses: readonly (number | null)[];
    /** FactDetail.nReviewid of its rows (review status); null or empty = none set (Open). */
    readonly reviews?: readonly (number | null)[];
    readonly groups: readonly string[];
}

export interface ReaderLookups {
    /** The fact named by id, read for the caller; null when there is no such fact; 'down' when the read failed. */
    fact(nFSid: string, user: string): Promise<StoredFact | null | 'down'>;
    /** The review status code "Open" (Codemaster category 27); null when the case has none; 'down' on failure. */
    openReviewId(): Promise<number | null | 'down'>;
}

export type ReaderRoutePlan = (src: Record<string, unknown>, lookups: ReaderLookups, user: string) => Promise<ReaderPlanResult>;
export interface ReaderRoute {
    readonly method: 'GET' | 'POST' | 'PUT' | 'DELETE';
    /** Controller path and handler path, as Nest routes them (matched case-blind at the end of the URL path). */
    readonly path: string;
    /** The key the route is about (the refusal names it when the caller is not identified). */
    readonly base: ReaderKey;
    readonly plan: ReaderRoutePlan;
}

/** The most ids one list may name (more is refused as invalid). */
export const READER_MAX_IDS = 5000;

const INVALID = Symbol('invalid');
type Invalid = typeof INVALID;

/** One id field: null when the DTO reads it as empty, the lower-case uuid, or INVALID. */
function idOf(value: unknown): string | null | Invalid {
    if (value === undefined || value === null || value === '' || value === 'null' || value === 'undefined' || value == '0') return null;
    return isUuidText(value) ? (value as string).toLowerCase() : INVALID;
}

/** A list (an array or its JSON text): [] when absent or empty, the items, or INVALID. */
function listOf(value: unknown): unknown[] | Invalid {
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
    if (!Array.isArray(v) || v.length > READER_MAX_IDS) return INVALID;
    return v;
}

/** The ids of a list: each item an id (or, with `key`, an object whose `key` is an id). Empty ids are skipped. */
function idsOf(value: unknown, key?: string): string[] | Invalid {
    const list = listOf(value);
    if (list === INVALID) return INVALID;
    const out = new Set<string>();
    for (const item of list) {
        let raw: unknown = item;
        if (key !== undefined) {
            if (item === null || typeof item !== 'object' || Array.isArray(item)) return INVALID;
            raw = (item as Record<string, unknown>)[key];
        }
        const id = idOf(raw);
        if (id === INVALID) return INVALID;
        if (id !== null) out.add(id);
    }
    return [...out];
}

/** fact/insertfact jFl `[[nBundledetailid, Linktype], ...]` (et_fact_insert_links reads item 0), jTasks / jContacts id lists. */
function createLinks(src: Record<string, unknown>): { docs: string[]; tasks: string[]; contacts: string[] } | Invalid {
    const fl = listOf(src.jFl);
    if (fl === INVALID) return INVALID;
    const firsts: unknown[] = [];
    for (const entry of fl) {
        if (!Array.isArray(entry)) return INVALID;
        firsts.push(entry[0]);
    }
    const docs = idsOf(firsts);
    const tasks = idsOf(src.jTasks);
    const contacts = idsOf(src.jContacts);
    if (docs === INVALID || tasks === INVALID || contacts === INVALID) return INVALID;
    return { docs, tasks, contacts };
}

/** The Private Analysis Groups a save asks for (undefined = leaves them alone), or INVALID. */
function groupsOf(src: Record<string, unknown>): string[] | undefined | Invalid {
    try {
        return requestedPrivateGroups(src);
    } catch {
        return INVALID;
    }
}

/** A status field: undefined when absent, the whole number, or INVALID. */
function statusOf(value: unknown): number | undefined | Invalid {
    if (value === undefined || value === null || value === '') return undefined;
    const n = Number(value);
    return Number.isInteger(n) && n >= 0 ? n : INVALID;
}

/** Plan builder: collects case ids and refs, reports the first unreadable field. */
export class ReaderPlanBuilder {
    readonly caseIds: string[] = [];
    readonly refs: ReaderRef[] = [];
    bad = false;

    constructor(private readonly src: Record<string, unknown>) {}

    case(field = 'nCaseid'): this {
        this.addCase(this.one(field));
        return this;
    }

    addCase(id: string | null | undefined): this {
        if (id && !this.caseIds.includes(id)) this.caseIds.push(id);
        return this;
    }

    ref(kind: ReaderRefKind, field: string): this {
        const id = this.one(field);
        if (id) this.push(kind, [id]);
        return this;
    }

    many(kind: ReaderRefKind, field: string, key?: string): this {
        const ids = idsOf(this.src[field], key);
        if (ids === INVALID) this.bad = true;
        else if (ids.length) this.push(kind, ids);
        return this;
    }

    done(keys: ReaderKey[]): ReaderPlanResult {
        return this.bad ? 'invalid' : { keys, caseIds: this.caseIds, refs: this.refs };
    }

    private one(field: string): string | null {
        const id = idOf(this.src[field]);
        if (id === INVALID) {
            this.bad = true;
            return null;
        }
        return id;
    }

    private push(kind: ReaderRefKind, ids: string[]): void {
        const same = this.refs.find((r) => r.kind === kind);
        if (same) for (const id of ids) if (!same.ids.includes(id)) same.ids.push(id);
        if (!same) this.refs.push({ kind, ids: [...ids] });
    }
}

/** A plan builder over the request fields. */
export const planOf = (src: Record<string, unknown>) => new ReaderPlanBuilder(src);

/** Any id of `asked` the stored list does not hold. */
function adds(asked: readonly string[], stored: readonly string[]): boolean {
    const have = new Set(stored.map((id) => id.toLowerCase()));
    return asked.some((id) => !have.has(id));
}

/** The requested groups differ from the stored ones (undefined = not asked: no change). */
function groupsChange(asked: string[] | undefined, stored: readonly string[]): boolean {
    if (asked === undefined) return false;
    const have = new Set(stored.map((id) => id.toLowerCase()));
    return asked.length !== have.size || asked.some((id) => !have.has(id));
}

/** The request fields of the dispute and review statuses (coreapi fact/factupdate sends nStatus and no review). */
export interface StatusFields {
    readonly dispute: string;
    readonly review?: string;
}
export const FACT_STATUS_FIELDS: StatusFields = Object.freeze({ dispute: 'nSt', review: 'nRv' });

/**
 * Does the save change the dispute (nSt) or review (nRv) status? nSt compared with the stored statuses (none = 0, Not
 * Assessed); nRv only when a positive code (the SP writes nothing for 0), compared with the stored reviews (none = Open).
 */
async function statusChange(
    src: Record<string, unknown>, stored: StoredFact | null, lookups: ReaderLookups, fields: StatusFields,
): Promise<boolean | Invalid | 'down'> {
    const nSt = statusOf(src[fields.dispute]);
    const nRv = fields.review ? statusOf(src[fields.review]) : undefined;
    if (nSt === INVALID || nRv === INVALID) return INVALID;
    if (nSt !== undefined) {
        const statuses = stored?.statuses?.length ? stored.statuses : [null];
        if (statuses.some((s) => (s ?? 0) !== nSt)) return true;
    }
    if (nRv !== undefined && nRv > 0) {
        const reviews = stored?.reviews?.length ? stored.reviews : [null];
        let open: number | null | undefined;
        for (const r of reviews) {
            let have = r;
            if (have === null || have === undefined) {
                if (open === undefined) {
                    const read = await lookups.openReviewId();
                    if (read === 'down') return 'down';
                    open = read;
                }
                have = open;
            }
            if (have !== nRv) return true;
        }
    }
    return false;
}

/** The extra keys of a Fact save: status, new links, changed groups (Fact-only keys are not asked of a QFact). */
async function factExtras(
    src: Record<string, unknown>, stored: StoredFact | null, lookups: ReaderLookups,
    links: { docs: readonly string[]; tasks: readonly string[]; contacts: readonly string[] } | null,
    groups: string[] | undefined, isFact: boolean, fields: StatusFields = FACT_STATUS_FIELDS,
): Promise<ReaderKey[] | Invalid | 'down'> {
    const extra: ReaderKey[] = [];
    if (isFact) {
        const status = await statusChange(src, stored, lookups, fields);
        if (status === INVALID || status === 'down') return status;
        if (status) extra.push(READER.SET_STATUS);
        if (links && (adds(links.docs, stored?.docs ?? []) || adds(links.tasks, stored?.tasks ?? []) || adds(links.contacts, stored?.contacts ?? []))) {
            extra.push(READER.ADD_FACT_LINKS);
        }
    }
    if (groupsChange(groups, stored?.groups ?? [])) extra.push(READER.PUT_MARKS_IN_GROUP);
    return extra;
}

/** A QFact capture: Capture QFacts, and Put marks in a group when it files the QFact in any group. */
export function capturePlan(src: Record<string, unknown>, docField?: string): ReaderPlanResult {
    const groups = groupsOf(src);
    if (groups === INVALID) return 'invalid';
    const plan = planOf(src).case().ref('session', 'nSesid');
    if (docField) plan.ref('document', docField);
    return plan.done(groups?.length ? [READER.CAPTURE_QFACT, READER.PUT_MARKS_IN_GROUP] : [READER.CAPTURE_QFACT]);
}

/** fact/insertfact: a QFact capture (cFtype QF), a convert of the caller's own QFact (nQFSid), or a Fact create. */
export async function insertFactPlan(src: Record<string, unknown>, lookups: ReaderLookups, user: string): Promise<ReaderPlanResult> {
    const nQFSid = idOf(src.nQFSid);
    const groups = groupsOf(src);
    const links = createLinks(src);
    if (nQFSid === INVALID || groups === INVALID || links === INVALID) return 'invalid';
    const plan = planOf(src).case().ref('session', 'nSesid').ref('document', 'nBDid');
    if (nQFSid) {
        const stored = await lookups.fact(nQFSid, user);
        if (stored === 'down') return 'down';
        if (stored && String(stored.cFType).toUpperCase() === 'QF' && stored.owner !== false) {
            const extra = await factExtras(src, stored, lookups, links, groups, true);
            if (extra === INVALID) return 'invalid';
            if (extra === 'down') return 'down';
            return plan.addCase(stored.nCaseid).done([READER.CONVERT_QFACT, ...extra]);
        }
    }
    if (String(src.cFtype ?? '').toUpperCase() === 'QF') {
        return plan.done(groups?.length ? [READER.CAPTURE_QFACT, READER.PUT_MARKS_IN_GROUP] : [READER.CAPTURE_QFACT]);
    }
    const extra = await factExtras(src, null, lookups, links, groups, true);
    if (extra === INVALID) return 'invalid';
    if (extra === 'down') return 'down';
    return plan.done([READER.CREATE_FACT, ...extra]);
}

/** An edit of a stored fact: the stored type picks the QFact or Fact key; `linksOf` reads the route's link fields. */
export function editFactPlan(
    linksOf: (src: Record<string, unknown>) => { docs: readonly string[]; tasks: readonly string[]; contacts: readonly string[] } | null,
    fields: StatusFields = FACT_STATUS_FIELDS,
): ReaderRoutePlan {
    return async (src, lookups, user) => {
        const nFSid = idOf(src.nFSid);
        const groups = groupsOf(src);
        const links = linksOf(src);
        if (nFSid === INVALID || groups === INVALID || links === null) return 'invalid';
        if (!nFSid) return 'none';
        const stored = await lookups.fact(nFSid, user);
        if (stored === 'down') return 'down';
        if (!stored) return 'none';
        const isFact = String(stored.cFType).toUpperCase() !== 'QF';
        const extra = await factExtras(src, stored, lookups, links, groups, isFact, fields);
        if (extra === INVALID) return 'invalid';
        if (extra === 'down') return 'down';
        return planOf(src).addCase(stored.nCaseid).ref('session', 'nSesid').ref('document', 'nBundledetailid')
            .done([isFact ? READER.EDIT_FACT : READER.EDIT_QFACT, ...extra]);
    };
}

/** For edits that write no link (a note): no links. */
export const NO_LINKS = () => ({ docs: [] as string[], tasks: [] as string[], contacts: [] as string[] });

/** factsheet/delete: the stored type picks Delete QFacts or Delete Facts (never the body). */
export const deleteFactPlan: ReaderRoutePlan = async (src, lookups, user) => {
    const nFSid = idOf(src.nFSid);
    if (nFSid === INVALID) return 'invalid';
    if (!nFSid) return 'none';
    const stored = await lookups.fact(nFSid, user);
    if (stored === 'down') return 'down';
    if (!stored) return 'none';
    const isQ = String(stored.cFType).toUpperCase() === 'QF';
    return planOf(src).addCase(stored.nCaseid).done([isQ ? READER.DELETE_QFACT : READER.DELETE_FACT]);
};

/** A plan that needs no stored row. */
export const syncPlan = (fn: (src: Record<string, unknown>) => ReaderPlanResult): ReaderRoutePlan => async (src) => fn(src);


/** The URL path, lower-case, without query, fragment, doubled or trailing slashes. */
function normalisedPath(url: string): string {
    const path = String(url ?? '').split('?')[0].split('#')[0];
    return ('/' + path.split('/').filter(Boolean).join('/')).toLowerCase();
}

/** The route of `routes` a request is (METHOD and the end of its URL path, case-blind), or undefined. Any card's table. */
export function matchReaderRoute<T extends Pick<ReaderRoute, 'method' | 'path'>>(routes: readonly T[], method: string, url: string): T | undefined {
    const m = String(method ?? '').toUpperCase();
    const path = normalisedPath(url);
    return routes.find((r) => r.method === m && path.endsWith('/' + r.path.toLowerCase()));
}
