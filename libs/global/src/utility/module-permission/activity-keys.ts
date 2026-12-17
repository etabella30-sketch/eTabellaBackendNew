import { ForbiddenException, Logger, ServiceUnavailableException } from '@nestjs/common';
import { CardKeyDb, CardKeyRefusal, CardKeyRules, cardKeyRefused, cardMemberKeyRefusal } from './card-key-check';

/**
 * Activity and notifications card (plan docs/superpowers/plans/2026-12-13-activity-and-notifications-card.md in the
 * front-end repo, owner D1-D9 (a)): the 2 keys shown on the role pages, the refusal sentences (the front end's
 * core/auth/activity-card.ts, word for word) and the checks the coreapi routes and the socket-app push ask.
 *
 *  - No key has an old code; a super admin is let through by et_my_case_allows itself.
 *  - D1 (a) View case activity: Case Home's document activity, the Evidence activity page, the dashboard feed and the
 *    old Case Activity Log routes. D2 (a) Use notification inbox: the server inbox per case (list, count, open, seen,
 *    dismiss) and (D4 a) the push of a notice of that case.
 */
export const ACT = Object.freeze({
    VIEW: 'act.view_case_activity',
    INBOX: 'act.use_notification_inbox',
} as const);
export type ActKey = (typeof ACT)[keyof typeof ACT];

const no = (what: string) => `You do not have permission to ${what} in this case.`;

/** The refusal sentence of each key; the front end adds who can give access. */
export const ACT_DENIED: Readonly<Record<ActKey, string>> = Object.freeze({
    [ACT.VIEW]: no('view case activity'),
    [ACT.INBOX]: no('use the notification inbox'),
});

/** The card's rules for the shared check: no old code, and no key needs one. */
export const ACT_RULES: CardKeyRules = Object.freeze({
    denied: ACT_DENIED,
    oldCodeOf: Object.freeze({}),
    alsoNeeds: () => undefined,
});

export const actKeyRefused = (key: string): CardKeyRefusal => cardKeyRefused(ACT_RULES, key);

/**
 * A route in the named case: resolves when the key is on for the caller there (or the caller has no active team row
 * there: the route's own membership checks decide, as for the other cards); else ForbiddenException (403, flat body with
 * the key and its sentence), or ServiceUnavailableException (503) when the key cannot be read.
 */
export async function assertActKey(db: CardKeyDb, nUserid: unknown, nCaseid: unknown, key: ActKey): Promise<void> {
    const refusal = await cardMemberKeyRefusal(db, ACT_RULES, nCaseid, nUserid, [key]);
    if (!refusal) return;
    throw refusal.status === 503 ? new ServiceUnavailableException(refusal.body) : new ForbiddenException(refusal.body);
}

/** $1 person, $2 the cases (uuid[]), $3 the key: the cases where it is on for the person, one row each. */
export const ACT_ALLOWED_CASES_SQL =
    `SELECT c::text AS "nCaseid" FROM unnest($2::uuid[]) AS c WHERE public.et_my_case_allows(c, $1::uuid, $3)`;

const UUID_TEXT = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const logger = new Logger('ActivityKeys');

/**
 * The cases of `caseIds` where the key is on for the person, in one query (ids that are not case ids are left out); an
 * empty set for no cases; 'down' when the read fails (the caller fails closed).
 */
export async function actAllowedCases(db: CardKeyDb, nUserid: unknown, caseIds: readonly unknown[], key: ActKey): Promise<Set<string> | 'down'> {
    const ids = caseIds.filter((c): c is string => typeof c === 'string' && UUID_TEXT.test(c));
    if (!ids.length) return new Set();
    try {
        const res: any = await db.rowQuery(ACT_ALLOWED_CASES_SQL, [nUserid, ids, key]);
        if (!res?.success) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
        const on = new Set((res.data ?? []).map((r: any) => String(r?.nCaseid ?? '').toLowerCase()));
        return new Set(ids.filter((c) => on.has(c.toLowerCase())));
    } catch (error) {
        logger.error(`key list read failed (${key}): ${(error as Error)?.message ?? error}`);
        return 'down';
    }
}
