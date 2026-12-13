import { Logger } from '@nestjs/common';

/**
 * The reply of a failed database call, without the database's own words (Workspace card W4, 2026-12-13).
 *
 * DbService.executeRef answers a failed procedure with `{ success: false, error }`, `error` being the pg
 * DatabaseError. Sent back as `error`, its JSON carries the SQL inside the procedure (internalQuery), the
 * function and line (where), table / column / constraint names, values (detail) and the server's own source
 * location (file / line / routine). The failure is logged here, server side, and left out of the reply.
 *
 * One exception keeps its words: a refusal of an @app/permissions rule, which executeRef answers as
 * `{ success: false, error: <the rule's message>, code: <its DomainError code> }` before the procedure runs.
 * That message is written for the user (the Case mode rule's "Advanced records are view-only ..."), so it
 * stays in `error` as before.
 */
export interface DbFailureReply {
    msg: -1;
    value: string;
    error?: string;
}

/** Logs the failure of `step` and returns `{ msg: -1, value }` (plus a rule refusal's own words, see above). */
export function dbFailureReply(logger: Pick<Logger, 'error'>, step: string, value: string, failure: unknown): DbFailureReply {
    const res = failure as { error?: unknown; code?: unknown } | null | undefined;
    if (res && typeof res.error === 'string' && typeof res.code === 'string' && res.code) {
        return { msg: -1, value, error: res.error };
    }
    logger.error(`${step} failed: ${describeDbError(res && typeof res === 'object' && 'error' in res ? res.error : failure)}`);
    return { msg: -1, value };
}

/** One log line for a database failure: SQLSTATE, message and where it happened, never the whole object. */
function describeDbError(error: unknown): string {
    if (error === undefined || error === null) return 'no error reported';
    if (typeof error === 'object' && 'success' in (error as object)) return 'unexpected answer';
    if (typeof error === 'string') return error;
    const e = error as { code?: unknown; message?: unknown; where?: unknown };
    const parts = [e.code, e.message, e.where].filter((p) => typeof p === 'string' && p);
    return parts.length ? parts.join(' | ') : String(error);
}
