/*
 * Migration D (2026-12-04d, fix round 1): while a global role change holds the global roles key for more than about
 * 2 s, the case and global role functions answer { msg -1, value 'Roles are being updated, try again' }, and
 * et_case_seed_default_roles (called first by B's et_pm_update_modules, which cannot answer for it) raises that same
 * message with SQLSTATE 55P03 (lock_not_available). The routes pass the answer on as a normal answer and turn the
 * raised error into the same answer, so the page can say "try again" and no database text reaches the client.
 */

export const ROLES_BUSY_VALUE = 'Roles are being updated, try again';

/** The "try again" answer: a fresh object each time (a caller may add to it). */
export function rolesBusy(): { msg: -1; value: string } {
    return { msg: -1, value: ROLES_BUSY_VALUE };
}

/**
 * True when a failed DbService call means "the global roles key is busy". DbService.query keeps only the message of a
 * thrown error (a string), so there the seed's own message is matched exactly; a call inside a save transaction keeps
 * the error object, whose SQLSTATE (code 55P03) is checked.
 */
export function isRolesBusy(error: unknown): boolean {
    return isDbError(error, '55P03', ROLES_BUSY_VALUE);
}

/** PostgreSQL's primary message for SQLSTATE 40P01 (deadlock_detected). */
const DEADLOCK_MESSAGE = 'deadlock detected';

/**
 * True when a failed DbService call was aborted as a deadlock (SQLSTATE 40P01; PostgreSQL rolled that transaction back).
 * Migration E review E1: et_global_userrole_set and B's et_user_team_management can deadlock on the same person in the
 * same case; those two routes answer it with the "try again" answer. A write is never retried automatically.
 */
export function isDeadlock(error: unknown): boolean {
    return isDbError(error, '40P01', DEADLOCK_MESSAGE);
}

/** A DbService error: the message alone (DbService.query) matched exactly, or an error object by SQLSTATE or message. */
function isDbError(error: unknown, sqlstate: string, message: string): boolean {
    if (typeof error === 'string') {
        return error === message;
    }
    if (error && typeof error === 'object') {
        const { code, message: text } = error as { code?: unknown; message?: unknown };
        return code === sqlstate || text === message;
    }
    return false;
}
