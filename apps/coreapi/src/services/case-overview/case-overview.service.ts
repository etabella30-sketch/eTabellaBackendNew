import {
    BadRequestException, ForbiddenException, Injectable, NotFoundException, ServiceUnavailableException,
} from '@nestjs/common';
import type { RowQuery } from '@app/api-kernel';
import { DbService } from '@app/global/db/pg/db.service';
import { caseAccessException } from '@app/global/case-access';
import { CASE_ADMIN_ROLE_ID, callerTeamsOf, isUuidText, outsideCallerTeams } from '@app/permissions';
import { EDIT_CASE_DETAILS, VIEW_CASE } from '../../modules/case/case-card.middleware';
import { teamsOfCase } from '../team/team-case-scope';
import {
    CASE_KEYDATE_LIST_SP, CASE_KEYDATE_REMOVE_SP, CASE_KEYDATE_SAVE_SP, CASE_OVERVIEW_CHANGES_SP, CASE_OVERVIEW_SUMMARY_SP,
    CHANGES_LIMIT_DEFAULT, CHANGES_LIMIT_MAX, ChangeRow, KEYDATE_FIRST_DAY, KEYDATE_LAST_DAY, KEYDATE_TITLE_MAX,
    KeyDateRemoveReq, KeyDateRow, KeyDateSaveReq, KeyDatesReq, OverviewChangesReq, OverviewPeople, OverviewScope,
    OverviewSide, OverviewSummaryReq, OverviewWorkRow, SummaryJson,
} from '../../interfaces/case-overview.interface';

/** $1 = user, $2 = case: true when every active row's access end has passed (never for a super admin, not asked). */
export const CASE_ACCESS_ENDED_SQL = `SELECT public.et_case_access_ended($1::uuid, $2::uuid) AS "bEnded"`;

/**
 * $1 = case, $2 = user, $3 = CASE_ADMIN_ROLE_ID: a row when the user holds the Case Admin role on an ACTIVE row of the
 * case. isCaseAdmin()'s own query, read here so that a failed read is told apart from "not a Case Admin" (503, not 403;
 * Task 2 review N2). isCaseAdmin() itself is unchanged for its other callers. case-overview.sql-parity.spec.ts runs the
 * real isCaseAdmin() and fails if its query or parameter order ever differs from this copy.
 */
export const CASE_ADMIN_ROW_SQL = `SELECT 1 FROM "TeamRelation" WHERE "nCaseid" = $1 AND "nUserid" = $2 AND "nRoleid" = $3 AND "cStatus" = 'A'`;

/**
 * $1 = case, $2 = user, $3 = key: caseAllows()'s query. et_my_case_allows is true for a super admin, otherwise when the
 * case exists, is not archived, the access has not ended and the key is on for the person. Read here for the same N2
 * reason: caseAllows() answers false on a failed read. Pinned to caseAllows() by case-overview.sql-parity.spec.ts.
 */
export const CASE_ALLOWS_SQL = 'SELECT public.et_my_case_allows($1::uuid, $2::uuid, $3) AS ok';

/** $1 = case: whether the case exists (a case is deleted outright: there is no soft-deleted case to leave out). */
export const CASE_EXISTS_SQL = `SELECT EXISTS (SELECT 1 FROM "CaseMaster" c WHERE c."nCaseid" = $1::uuid) AS "bCase"`;

/**
 * A zone name as the IANA database writes them (Area/Location, UTC, Etc/GMT+5, EST5EDT): starts with a letter. An
 * offset such as '+05:30' is a zone to Intl but a POSIX zone to Postgres, which reads its sign the other way round.
 */
const ZONE_NAME = /^[A-Za-z][A-Za-z0-9_+-]*(?:\/[A-Za-z0-9_+-]+)*$/;
const DAY = /^\d{4}-\d{2}-\d{2}$/;

/**
 * The errors public."CaseKeyDate" raises for a bad title or day: check_violation (blank title), string_data_right_truncation
 * (over 200 characters), not_null_violation (no day). The service checks both before the call, so these are a second
 * line only; they are the caller's mistake (400), not the database being down (503). DbService passes the error object
 * inside a transaction, and only its message outside one, so both are read.
 */
const KEYDATE_INPUT_SQLSTATES = new Set(['23514', '22001', '23502']);
const KEYDATE_INPUT_MESSAGE = /violates check constraint|value too long for type|violates not-null constraint/i;

const caseAdminRequired = () => new ForbiddenException({ msg: -1, value: 'Case Admin rights required' });
/** CaseViewMiddleware's own 403 body (modules/case/case-card.middleware.ts), so the app reads both refusals alike. */
const viewCaseDenied = () =>
    new ForbiddenException({ message: 'You do not have permission to view this case.', cCode: 'permission_denied', cKey: VIEW_CASE });
const keyDatesLocked = () => new ForbiddenException({ msg: -1, value: 'You cannot edit key dates in this case' });
const tryAgain = () => new ServiceUnavailableException({ msg: -1, value: 'Try again' });
const keyDateNotFound = () => new NotFoundException({ msg: -1, value: 'Key date not found' });

const SIDES: readonly OverviewSide[] = ['C', 'R', 'T', 'S'];
const count = (n: unknown): number => (typeof n === 'number' && Number.isFinite(n) && n >= 0 ? Math.floor(n) : 0);

/**
 * The function's people figures, rebuilt key by key (final review FI4): the per-team rows of the scope's teams only
 * (second guard, as the work rows), the per-side rows as a known side and a count only, never a team id or name.
 */
function peopleOf(raw: unknown, allowed: ReadonlySet<string>): OverviewPeople {
    const p = (raw && typeof raw === 'object' ? raw : {}) as Record<string, unknown>;
    const list = (v: unknown): Record<string, unknown>[] =>
        (Array.isArray(v) ? v : []).filter((r): r is Record<string, unknown> => !!r && typeof r === 'object');
    return {
        signedInWeek: count(p.signedInWeek),
        total: count(p.total),
        roles: count(p.roles),
        overrides: count(p.overrides),
        teams: list(p.teams)
            .filter((r) => typeof r.nTeamid === 'string' && allowed.has(r.nTeamid.toLowerCase()))
            .map((r) => ({ nTeamid: r.nTeamid as string, people: count(r.people) })),
        sides: list(p.sides)
            .filter((r) => SIDES.includes(r.cSide as OverviewSide))
            .map((r) => ({ cSide: r.cSide as OverviewSide, people: count(r.people) })),
    };
}

/** A name Intl knows as a time zone (et_case_overview_summary raises on an unknown one; NULL would give 0 today). */
function isKnownTimeZone(tz: unknown): tz is string {
    if (typeof tz !== 'string' || tz.length > 64 || !ZONE_NAME.test(tz)) return false;
    try {
        new Intl.DateTimeFormat('en-US', { timeZone: tz });
        return true;
    } catch {
        return false;
    }
}

/** YYYY-MM-DD that is a real calendar day (2026-02-30 is not; Postgres would raise on it). */
function isRealDay(day: unknown): day is string {
    if (typeof day !== 'string' || !DAY.test(day)) return false;
    const d = new Date(`${day}T00:00:00Z`);
    return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === day;
}

/** A key date's day: a real calendar day, YYYY-MM-DD with no time, from KEYDATE_FIRST_DAY to KEYDATE_LAST_DAY. */
function isKeyDateDay(day: unknown): day is string {
    return isRealDay(day) && day >= KEYDATE_FIRST_DAY && day <= KEYDATE_LAST_DAY;
}

/**
 * The title as it is saved: trimmed at both ends of every kind of white space (spaces, tabs, line breaks, no-break
 * spaces), or null when that leaves nothing or more than KEYDATE_TITLE_MAX characters. Characters are counted as
 * Postgres counts them for varchar(200): by code point, so an emoji is one character, not two UTF-16 units.
 */
function keyDateTitle(title: unknown): string | null {
    if (typeof title !== 'string') return null;
    const trimmed = title.trim();
    const length = Array.from(trimmed).length;
    return length >= 1 && length <= KEYDATE_TITLE_MAX ? trimmed : null;
}

/**
 * A `date` column as YYYY-MM-DD. node-pg reads it as a Date at LOCAL midnight of that day (postgres-date): sent as JSON
 * that Date is an instant, the day before on a server east of UTC. Text (should a parser be registered) keeps its day.
 */
function dayText(value: unknown): string {
    if (value instanceof Date && !Number.isNaN(value.getTime())) {
        const pad = (n: number, width = 2) => String(n).padStart(width, '0');
        return `${pad(value.getFullYear(), 4)}-${pad(value.getMonth() + 1)}-${pad(value.getDate())}`;
    }
    if (typeof value === 'string') return /^\d{4}-\d{2}-\d{2}/.exec(value)?.[0] ?? value;
    return '';
}

/** One key date as the Overview gets it: the four fields only, whatever else the function returns. */
function keyDateOf(row: Record<string, unknown>): KeyDateRow {
    return { nKeydateid: row.nKeydateid as string, dDate: dayText(row.dDate), cTitle: row.cTitle as string, bDone: row.bDone === true };
}

/** The rows of the first cursor of an executeRef answer, or null when the call failed or the answer has no cursor. */
function cursorRows(res: any): Record<string, unknown>[] | null {
    return res?.success && Array.isArray(res.data) && Array.isArray(res.data[0]) ? res.data[0] : null;
}

/**
 * Recent changes (Task 6): the kinds of row et_case_overview_changes answers, by the first part of their cId (migration
 * 2026-12-16c pins the shapes), and what a Case Admin may see of each: the case-level kinds always; a person's row
 * when the person shares an active team with them; a team's row for one of their teams. Any other kind (the Excel
 * imports, and a kind this code does not know) never.
 */
const CHANGE_CASE_LEVEL: ReadonlySet<string> = new Set(['documents', 'role']);
const CHANGE_ABOUT_PERSON: ReadonlySet<string> = new Set(['person-permissions', 'access-end']);
const CHANGE_ABOUT_TEAM = 'team-permissions';

/** nLimit: none = the default; else a whole number from 1 to CHANGES_LIMIT_MAX (the DTO says the same), else 400. */
function changesLimit(value: unknown): number {
    if (value === undefined) return CHANGES_LIMIT_DEFAULT;
    if (typeof value === 'number' && Number.isInteger(value) && value >= 1 && value <= CHANGES_LIMIT_MAX) return value;
    throw new BadRequestException({ msg: -1, value: 'Invalid limit' });
}

/** One change as the route answers it (the three fields, dWhen as ISO 8601 UTC); null for a row that is not whole. */
function changeOf(row: unknown): ChangeRow | null {
    if (!row || typeof row !== 'object') return null;
    const { cId, dWhen, cText } = row as Record<string, unknown>;
    if (typeof cId !== 'string' || !cId || typeof cText !== 'string') return null;
    const when = dWhen instanceof Date ? dWhen : typeof dWhen === 'string' ? new Date(dWhen) : null;
    if (!when || Number.isNaN(when.getTime())) return null;
    return { cId, dWhen: when.toISOString(), cText };
}

/** A change's kind and the uuid its third part names (the person, or the team), lower-cased; null when there is none. */
function changeParts(cId: string): { kind: string; subject: string | null } {
    const parts = cId.split(':');
    return { kind: parts[0], subject: isUuidText(parts[2]) ? parts[2].toLowerCase() : null };
}

/** Whether a failed save is the table refusing the title or the day (see KEYDATE_INPUT_SQLSTATES). */
function isKeyDateInputError(error: unknown): boolean {
    if (typeof error === 'string') return KEYDATE_INPUT_MESSAGE.test(error);
    if (!error || typeof error !== 'object') return false;
    const { code, message } = error as { code?: unknown; message?: unknown };
    return (typeof code === 'string' && KEYDATE_INPUT_SQLSTATES.has(code))
        || (typeof message === 'string' && KEYDATE_INPUT_MESSAGE.test(message));
}

/**
 * Admin > Case > Overview (plan .superpowers/sdd/2026-12-16-case-overview, Task 2): every count of the page for one
 * case, read by et_case_overview_summary. The function trusts the scope it is given, so the scope is decided here
 * from the signed-in user only (JwtMiddleware's nMasterid and isAdmin), never from the request:
 *  - super admin: the whole case (every team), whatever team rows they also have (Review Focus 5);
 *  - Case Admin of the case (active row) whose access has not ended and who has View case on (final review FI1: the
 *    case read next to the Overview needs it too; refused with CaseViewMiddleware's own body): the case, and the work
 *    of their own active teams;
 *  - anyone else: 403 before the function runs.
 * Hard rule (2026-10-06): a team never sees another team's work, not even as counts. The work rows are filtered to
 * the scope's teams again after the function (second guard). A failed read is 503 "Try again"; no database text leaves.
 *
 * Recent changes (Task 6; migration 2026-12-16c): read by whoever scopeOf lets in; a Case Admin gets the case-level
 * rows and their own teams' and people's rows only, filtered by the function and again here (withinTeams).
 *
 * Key dates (Task 5; migration 2026-12-16b, whose functions check no access): read by whoever scopeOf lets in (D3);
 * added, changed and removed by canEditKeyDates (D2). The input is checked before any database call, the case must
 * exist, and a change or removal must match a live key date of THAT case (404 otherwise). Removing only marks the row
 * removed: nothing is ever deleted.
 */
@Injectable()
export class CaseOverviewService {
    constructor(private readonly db: DbService) {}

    /** callerTeamsOf's RowQuery port over DbService; a failed read throws (503), never "no teams". */
    private readonly rows: RowQuery = {
        rows: async <R>(sql: string, params: readonly unknown[]): Promise<readonly R[]> => {
            const res = await this.db.rowQuery(sql, [...params]);
            if (!res?.success || !Array.isArray(res.data)) throw tryAgain();
            return res.data as R[];
        },
    };

    /** The caller's scope in the case. Throws ForbiddenException (not allowed) or ServiceUnavailableException (lookup failed). */
    async scopeOf(caseId: string, userId: string, isAdmin: boolean): Promise<OverviewScope> {
        if (!isUuidText(caseId)) throw new BadRequestException({ msg: -1, value: 'Choose a case' });
        if (isAdmin) {
            const teams = await teamsOfCase(this.db, caseId);
            if (!teams) throw tryAgain();
            return { scope: 'case', teamIds: [...new Set(teams)].sort() };
        }
        if (!isUuidText(userId) || !(await this.isCaseAdminRow(caseId, userId))) throw caseAdminRequired();
        const ended = await this.db.rowQuery(CASE_ACCESS_ENDED_SQL, [userId, caseId]);
        if (!ended?.success || !Array.isArray(ended.data) || typeof ended.data[0]?.bEnded !== 'boolean') throw tryAgain();
        if (ended.data[0].bEnded) {
            // The case-access interceptor's own refusal (its body, the case id lower-cased as its gate sends it), so the
            // app says the same thing (Task 2 review N1).
            throw caseAccessException({ kind: 'ended', nCaseid: caseId.toLowerCase() }) ?? caseAdminRequired();
        }
        // After the ended check, so an ended person is told their access ended (final review FI1).
        if (!(await this.allows(caseId, userId, VIEW_CASE))) throw viewCaseDenied();
        const teams = await callerTeamsOf(this.rows, caseId, userId);
        return { scope: 'team', teamIds: [...teams].sort() };
    }

    async summary(q: OverviewSummaryReq, isAdmin: boolean): Promise<{ msg: 1; data: OverviewScope & SummaryJson }> {
        if (!isRealDay(q?.cDay)) throw new BadRequestException({ msg: -1, value: 'Invalid day' });
        if (!isKnownTimeZone(q.cTz)) throw new BadRequestException({ msg: -1, value: 'Unknown time zone' });

        const { scope, teamIds } = await this.scopeOf(q.nCaseid, q.nMasterid ?? '', isAdmin === true);
        // The documents counted are the ones the caller can open (final review FI3): the function needs who asks, the
        // token's user (JwtMiddleware sets nMasterid), for a super admin too.
        if (!isUuidText(q.nMasterid)) throw caseAdminRequired();
        const res = await this.db.executeRef(CASE_OVERVIEW_SUMMARY_SP, {
            nCaseid: q.nCaseid,
            nMasterid: q.nMasterid,
            bSuper: scope === 'case',
            jTeams: scope === 'case' ? [] : [...teamIds],
            cDay: q.cDay,
            cTz: q.cTz,
        });
        const json = res?.success ? res.data?.[0]?.[0]?.jSummary : null;
        if (!json || typeof json !== 'object') throw tryAgain();

        const allowed = new Set(teamIds);
        const work = (Array.isArray(json.work) ? json.work : []).filter((row: Partial<OverviewWorkRow> | null) =>
            typeof row?.nTeamid === 'string' && allowed.has(row.nTeamid.toLowerCase()));
        return {
            msg: 1,
            data: {
                scope, teamIds,
                documents: json.documents, pagination: json.pagination, realtime: json.realtime,
                people: peopleOf(json.people, allowed),
                work,
            },
        };
    }

    /**
     * GET case-overview/changes (Task 6): the newest changes of the case from the logs that exist (documents added, case
     * roles, person and team permission changes, Excel imports, access-end changes), newest first, at most nLimit
     * (default 8, 1 to 50). Who: scopeOf, as the summary. et_case_overview_changes does the team filtering from the
     * scope built here; for a Case Admin the rows are filtered again (withinTeams, second guard). Text only, never HTML.
     */
    async changes(q: OverviewChangesReq, isAdmin: boolean): Promise<{ msg: 1; data: ChangeRow[] }> {
        const nLimit = changesLimit(q?.nLimit);
        const { scope, teamIds } = await this.scopeOf(q?.nCaseid, q?.nMasterid ?? '', isAdmin === true);
        if (!isUuidText(q.nMasterid)) throw caseAdminRequired();      // uploads the caller can open (final review FI3)
        const rows = cursorRows(await this.db.executeRef(CASE_OVERVIEW_CHANGES_SP, {
            nCaseid: q.nCaseid,
            nMasterid: q.nMasterid,
            bSuper: scope === 'case',
            jTeams: scope === 'case' ? [] : [...teamIds],
            nLimit,
        }));
        if (!rows) throw tryAgain();
        let changes = rows.map(changeOf).filter((c): c is ChangeRow => c !== null);
        if (scope === 'team') changes = await this.withinTeams(changes, q.nCaseid, q.nMasterid ?? '', teamIds);
        return { msg: 1, data: changes.slice(0, nLimit) };
    }

    /**
     * The second guard on a Case Admin's changes (hard rule 2026-10-06; the function already applies it): the case-level
     * rows; a team's row only for one of their teams; a person's row only when the person shares an active team with
     * them in the case (outsideCallerTeams, the rule the share checks use); never an Excel import or a kind not known.
     * The people are looked up once, and only when a row names one. A lookup that fails is 503, never "show it".
     */
    private async withinTeams(changes: ChangeRow[], caseId: string, callerId: string, teamIds: readonly string[]): Promise<ChangeRow[]> {
        const teams = new Set(teamIds.map((t) => t.toLowerCase()));
        const people = changes.map((c) => changeParts(c.cId))
            .filter((p) => CHANGE_ABOUT_PERSON.has(p.kind) && p.subject !== null)
            .map((p) => p.subject as string);
        // On no team, nobody is on their team: no lookup is needed to leave every person out.
        let outside: ReadonlySet<string> = new Set(people);
        if (people.length > 0 && teams.size > 0) {
            try {
                outside = await outsideCallerTeams(this.rows, caseId, callerId, people);
            } catch {
                throw tryAgain();
            }
        }
        return changes.filter((c) => {
            const { kind, subject } = changeParts(c.cId);
            if (CHANGE_CASE_LEVEL.has(kind)) return true;
            if (kind === CHANGE_ABOUT_TEAM) return subject !== null && teams.has(subject);
            if (CHANGE_ABOUT_PERSON.has(kind)) return subject !== null && !outside.has(subject);
            return false;
        });
    }

    /**
     * D2 (fix round 1 ruling): who may add, change and remove key dates = who may edit the case details (POST
     * case/casebuilder, CaseEditMiddleware). The super admin; or a Case Admin of the case (an active row) for whom Edit
     * case details AND View case are on (owner 2026-12-11: "a case they cannot view is not theirs to edit"), checked in
     * the middleware's order through et_my_case_allows, which also needs the case open (not archived) and the access not
     * ended. A member is never allowed, whatever keys are on for them. Throws 503 when a check cannot be read: an
     * unanswered check never lets anyone through, and never tells a Case Admin "no rights" (N2). The parity spec pins
     * the decision and the reads to CaseEditMiddleware's.
     */
    async canEditKeyDates(caseId: string, userId: string, isAdmin: boolean): Promise<boolean> {
        if (isAdmin === true) return true;
        if (!isUuidText(caseId) || !isUuidText(userId)) return false;
        if (!(await this.isCaseAdminRow(caseId, userId))) return false;
        for (const key of [EDIT_CASE_DETAILS, VIEW_CASE]) {
            if (!(await this.allows(caseId, userId, key))) return false;
        }
        return true;
    }

    /** GET case-overview/keydates: the live key dates of the case, by date then title (D3: whoever scopeOf lets in). */
    async keyDates(q: KeyDatesReq, isAdmin: boolean): Promise<{ msg: 1; data: KeyDateRow[] }> {
        await this.scopeOf(q?.nCaseid, q?.nMasterid ?? '', isAdmin === true);
        const rows = cursorRows(await this.db.executeRef(CASE_KEYDATE_LIST_SP, { nCaseid: q.nCaseid }));
        if (!rows) throw tryAgain();
        return { msg: 1, data: rows.map(keyDateOf) };
    }

    /** POST case-overview/keydate: adds a key date (no nKeydateid) or changes a live one of this case; answers the row. */
    async saveKeyDate(q: KeyDateSaveReq, isAdmin: boolean): Promise<{ msg: 1; data: KeyDateRow }> {
        // Every field is checked before the database is asked anything: the table's own checks are never the path.
        if (!isUuidText(q?.nCaseid)) throw new BadRequestException({ msg: -1, value: 'Choose a case' });
        if (!isKeyDateDay(q.dDate)) throw new BadRequestException({ msg: -1, value: 'Invalid date' });
        const cTitle = keyDateTitle(q.cTitle);
        if (cTitle === null) throw new BadRequestException({ msg: -1, value: 'Enter a title of 1 to 200 characters' });
        const nKeydateid = q.nKeydateid ?? null;
        if (nKeydateid !== null && !isUuidText(nKeydateid)) throw new BadRequestException({ msg: -1, value: 'Choose a key date' });
        if (typeof q.bDone !== 'boolean') throw new BadRequestException({ msg: -1, value: 'Done must be true or false' });

        const nMasterid = await this.editorOf(q.nCaseid, q.nMasterid, isAdmin);
        const res = await this.db.executeRef(CASE_KEYDATE_SAVE_SP, {
            nCaseid: q.nCaseid, nKeydateid, dDate: q.dDate, cTitle, bDone: q.bDone, nMasterid,
        });
        if (!res?.success && isKeyDateInputError(res?.error)) {
            throw new BadRequestException({ msg: -1, value: 'Check the date and title' });
        }
        const rows = cursorRows(res);
        if (!rows) throw tryAgain();
        if (!rows.length) {
            // A change matches only a live key date of THIS case: another case's id, a removed or an unknown one is no
            // row and nothing changed. An add always returns the row it made, so no row there is a failure.
            if (nKeydateid !== null) throw keyDateNotFound();
            throw tryAgain();
        }
        return { msg: 1, data: keyDateOf(rows[0]) };
    }

    /** POST case-overview/keydate/remove: marks a live key date of this case removed. The row is kept, never deleted. */
    async removeKeyDate(q: KeyDateRemoveReq, isAdmin: boolean): Promise<{ msg: 1 }> {
        if (!isUuidText(q?.nCaseid)) throw new BadRequestException({ msg: -1, value: 'Choose a case' });
        if (!isUuidText(q.nKeydateid)) throw new BadRequestException({ msg: -1, value: 'Choose a key date' });

        const nMasterid = await this.editorOf(q.nCaseid, q.nMasterid, isAdmin);
        const rows = cursorRows(await this.db.executeRef(CASE_KEYDATE_REMOVE_SP, {
            nCaseid: q.nCaseid, nKeydateid: q.nKeydateid, nMasterid,
        }));
        if (!rows) throw tryAgain();
        if (!rows.length) throw keyDateNotFound();
        return { msg: 1 };
    }

    /**
     * The signed-in user, once they may edit key dates (canEditKeyDates) in a case that exists. The row records them as
     * its author, so a write needs one (JwtMiddleware's nMasterid). Refused before the case is looked up, so a refusal
     * says nothing about which cases exist. 403 not allowed, 404 no such case, 503 a check could not be read.
     */
    private async editorOf(caseId: string, userId: unknown, isAdmin: boolean): Promise<string> {
        if (!isUuidText(userId) || !(await this.canEditKeyDates(caseId, userId, isAdmin === true))) throw keyDatesLocked();
        const res = await this.db.rowQuery(CASE_EXISTS_SQL, [caseId]);
        if (!res?.success || !Array.isArray(res.data) || typeof res.data[0]?.bCase !== 'boolean') throw tryAgain();
        // A super admin passes the case-access gate for any case id; the functions would add a key date to no case.
        if (!res.data[0].bCase) throw new NotFoundException({ msg: -1, value: 'Case not found' });
        return userId;
    }

    /** Whether the user is a Case Admin of the case (an active row). A failed read throws 503, never "no". */
    private async isCaseAdminRow(caseId: string, userId: string): Promise<boolean> {
        const res = await this.db.rowQuery(CASE_ADMIN_ROW_SQL, [caseId, userId, CASE_ADMIN_ROLE_ID]);
        if (!res?.success || !Array.isArray(res.data)) throw tryAgain();
        return res.data.length > 0;
    }

    /** et_my_case_allows for one key. A failed read throws 503, never "no". */
    private async allows(caseId: string, userId: string, key: string): Promise<boolean> {
        const res = await this.db.rowQuery(CASE_ALLOWS_SQL, [caseId, userId, key]);
        if (!res?.success || !Array.isArray(res.data)) throw tryAgain();
        return res.data[0]?.ok === true;
    }
}
