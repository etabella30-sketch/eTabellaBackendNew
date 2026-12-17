import { Logger } from '@nestjs/common';
import { isModuleBlocked, ModulePermissionRow } from '@app/permissions';
import { DbService } from '../../db/pg/db.service';
import { CASE_KEY_SQL } from './case-keys';

/**
 * The key check every app-side card shares (Reader and analysis: reader-keys.ts; Workspace: workspace-keys.ts): a write
 * or read asks its card keys for the signed-in user in a case before any work.
 *
 *  - A key without an old code is on when et_my_case_allows says so (a super admin, or an open case where the key is on
 *    for the person: own change, then team, then role).
 *  - A key with an old code follows only that code's switch rule: refused when the code is denied for the person AND its
 *    switch is on (@app/permissions isModuleBlocked).
 *  - A card may also put a key behind an old code it does not own (Reader: FDW on the Fact writes; Workspace: TS on the
 *    task writes), by the same switch rule, on top of the key itself.
 *  - A check that cannot be read refuses (503 "Try again").
 */
const logger = new Logger('CardKeys');

export const CARD_NOT_CHECKED = 'Your permissions could not be checked. Try again.';

export interface CardKeyRefusal {
    status: 403 | 503;
    body: { msg: -1; value: string; message: string; cCode?: 'permission_denied'; cKey?: string };
}

/** The database port the check needs (DbService.rowQuery and executeRef). */
export type CardKeyDb = Pick<DbService, 'rowQuery' | 'executeRef'>;

/** A card's rules: the refusal sentence of each key, its old-code keys, and the old code a key also needs. */
export interface CardKeyRules {
    readonly denied: Readonly<Record<string, string>>;
    /** Keys checked only by their old code's switch rule. */
    readonly oldCodeOf: Readonly<Record<string, string>>;
    /** The old code (switch rule) a key needs on top of itself, or undefined. */
    readonly alsoNeeds: (key: string) => string | undefined;
}

const UUID_TEXT = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const isId = (v: unknown): v is string => typeof v === 'string' && UUID_TEXT.test(v);

export const cardKeyRefused = (rules: CardKeyRules, key: string): CardKeyRefusal => {
    const sentence = rules.denied[key] ?? 'You do not have permission to do this in this case.';
    return { status: 403, body: { msg: -1, value: sentence, message: sentence, cCode: 'permission_denied', cKey: key } };
};
export const cardNotChecked = (): CardKeyRefusal =>
    ({ status: 503, body: { msg: -1, value: 'Try again', message: CARD_NOT_CHECKED } });

/**
 * null when every one of `keys` is allowed for the person in the case; else the refusal of the first key that is not
 * (403 with its key and sentence), or 503 when a check cannot be read. A super admin is let through by the caller.
 */
export async function cardKeyRefusal(db: CardKeyDb, rules: CardKeyRules, nCaseid: unknown, nUserid: unknown, keys: readonly string[]): Promise<CardKeyRefusal | null> {
    if (!keys.length) return null;
    if (!isId(nCaseid) || !isId(nUserid)) return cardKeyRefused(rules, keys[0]);

    let row: ModulePermissionRow | null | undefined;
    const moduleRow = async (): Promise<ModulePermissionRow | null | 'down'> => {
        if (row !== undefined) return row;
        try {
            const res: any = await db.executeRef('pm_get_user_permission', { nCaseid, nMasterid: nUserid });
            if (!res?.success) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
            const r = res.data?.[0]?.[0];
            row = r ? { jPermission: r.jPermission ?? null, jEnforced: r.jEnforced ?? [] } : null;
            return row;
        } catch (error) {
            logger.error(`old-code read failed: ${(error as Error)?.message ?? error}`);
            return 'down';
        }
    };
    const keyOn = async (key: string): Promise<boolean | 'down'> => {
        try {
            const res: any = await db.rowQuery(CASE_KEY_SQL, [nCaseid, nUserid, key]);
            if (!res?.success) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
            return res.data?.[0]?.ok === true;
        } catch (error) {
            logger.error(`key check failed (${key}): ${(error as Error)?.message ?? error}`);
            return 'down';
        }
    };
    const blockedBy = async (code: string): Promise<boolean | 'down'> => {
        const r = await moduleRow();
        return r === 'down' ? 'down' : isModuleBlocked(r, code);
    };

    for (const key of keys) {
        const code = rules.oldCodeOf[key];
        if (code) {
            const blocked = await blockedBy(code);
            if (blocked === 'down') return cardNotChecked();
            if (blocked) return cardKeyRefused(rules, key);
            continue;
        }
        const on = await keyOn(key);
        if (on === 'down') return cardNotChecked();
        if (!on) return cardKeyRefused(rules, key);
        const extra = rules.alsoNeeds(key);
        if (extra) {
            const blocked = await blockedBy(extra);
            if (blocked === 'down') return cardNotChecked();
            if (blocked) return cardKeyRefused(rules, key);
        }
    }
    return null;
}

/** $1 case, $2 person: one row { ok } = the person holds an ACTIVE team row in the case (a member). */
export const ACTIVE_MEMBER_SQL =
    `SELECT EXISTS (SELECT 1 FROM "TeamRelation" WHERE "nCaseid" = $1::uuid AND "nUserid" = $2::uuid AND "cStatus" = 'A') AS ok`;

/**
 * cardKeyRefusal for a member of the case. A person with no active team row (a session assignee, whom the routes'
 * session rule lets do their own work) has no catalogue: they keep today's rule, so null. 503 when membership cannot be
 * read.
 */
export async function cardMemberKeyRefusal(db: CardKeyDb, rules: CardKeyRules, nCaseid: unknown, nUserid: unknown, keys: readonly string[]): Promise<CardKeyRefusal | null> {
    if (!keys.length) return null;
    if (!isId(nCaseid) || !isId(nUserid)) return cardKeyRefused(rules, keys[0]);
    try {
        const res: any = await db.rowQuery(ACTIVE_MEMBER_SQL, [nCaseid, nUserid]);
        if (!res?.success) throw new Error(String(res?.error?.message ?? res?.error ?? 'no result'));
        if (res.data?.[0]?.ok !== true) return null;
    } catch (error) {
        logger.error(`membership read failed: ${(error as Error)?.message ?? error}`);
        return cardNotChecked();
    }
    return cardKeyRefusal(db, rules, nCaseid, nUserid, keys);
}
