/*
 * Case Users Import (owner 2026-12-10). The browser sends each row as typed; "Access until" (d) is a day, read in the
 * case time zone. This turns it into the access end et_case_members_bulk_add stores (a: the first instant of the next
 * day there, as Task 27 R4 does for one person), or marks the row x 'invalid_date' when the day cannot be read or has
 * already passed. The function gives such a row the status invalid_date and adds nobody from it.
 */
import { ACCESS_LIMIT_DATE_RE, parseYmd, startOfNextDayUtc } from './access-limit-zone';

/** One row of the request, as the browser read it from the file. */
export interface CaseMemberImportRowIn {
    n: number;
    e: string;
    t?: string;
    r?: string;
    d?: string;
}

/** One row as et_case_members_bulk_add reads it. */
export interface CaseMemberImportRowOut {
    n: number;
    e: string;
    t: string;
    r: string;
    a: string | null;
    x: 'invalid_date' | null;
}

const DMY_RE = /^(\d{2})\/(\d{2})\/(\d{4})$/;

/** yyyy-mm-dd of a real day written as yyyy-mm-dd or dd/mm/yyyy, else null. */
function readDay(text: string): string | null {
    if (ACCESS_LIMIT_DATE_RE.test(text)) return parseYmd(text) ? text : null;
    const m = DMY_RE.exec(text);
    if (!m) return null;
    const ymd = `${m[3]}-${m[2]}-${m[1]}`;
    return parseYmd(ymd) ? ymd : null;
}

/** The calendar day (yyyy-mm-dd) at `now` in `zone`. */
export function todayInZone(zone: string, now: Date = new Date()): string {
    const parts = new Intl.DateTimeFormat('en-CA', { timeZone: zone, year: 'numeric', month: '2-digit', day: '2-digit' }).formatToParts(now);
    const part = (type: string) => parts.find((p) => p.type === type)?.value ?? '';
    return `${part('year')}-${part('month')}-${part('day')}`;
}

/**
 * The rows et_case_members_bulk_add reads, in the same order. A blank day is no access end; a day before `todayYmd`
 * (in `zone`) or one that cannot be read is x 'invalid_date'. n, e, t and r pass as sent: the function trims and
 * matches them.
 */
export function toImportRows(rows: readonly CaseMemberImportRowIn[], zone: string, todayYmd: string): CaseMemberImportRowOut[] {
    return rows.map((row) => {
        const base = { n: row.n, e: row.e, t: row.t ?? '', r: row.r ?? '' };
        const text = typeof row.d === 'string' ? row.d.trim() : '';
        if (!text) return { ...base, a: null, x: null };
        const day = readDay(text);
        const end = day && day >= todayYmd ? startOfNextDayUtc(day, zone) : null;
        return end ? { ...base, a: end.toISOString(), x: null } : { ...base, a: null, x: 'invalid_date' as const };
    });
}

/** True when some row has an "Access until" day (only then is the case time zone needed). */
export function anyAccessDay(rows: readonly CaseMemberImportRowIn[]): boolean {
    return rows.some((row) => typeof row.d === 'string' && row.d.trim() !== '');
}
