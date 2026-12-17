/** Test helpers for dbFailureReply (Workspace card W4): a realistic pg error and the check that none of it is sent. */

/** What node-pg puts on a DatabaseError (pg-protocol parser.js): every field but `message` is enumerable. */
export function pgError(): Error {
    const e: any = new Error('insert or update on table "TaskShared" violates foreign key constraint "fk_taskshared_user"');
    Object.assign(e, {
        length: 312, name: 'error', severity: 'ERROR', code: '23503',
        detail: 'Key ("nUserid")=(77777777-7777-4777-8777-777777777777) is not present in table "UserMaster".',
        schema: 'public', table: 'TaskShared', constraint: 'fk_taskshared_user',
        internalQuery: 'INSERT INTO "TaskShared"("nTaskid","nUserid") SELECT $1, x.u FROM secret_view x',
        where: 'PL/pgSQL function et_task_insert_assign_v2(jsonb) line 42 at SQL statement',
        file: 'ri_triggers.c', line: '2608', routine: 'ri_ReportViolation',
    });
    return e;
}

/** Words of a database error that must never reach a reply. */
export const DB_WORDS = ['TaskShared', 'UserMaster', 'fk_taskshared_user', 'secret_view', 'et_task_insert_assign_v2', 'ri_triggers', '23503', 'ECONNREFUSED'];

/** The DB_WORDS found in a reply's JSON (none expected). */
export function dbWordsIn(reply: unknown): string[] {
    const json = JSON.stringify(reply) ?? '';
    return DB_WORDS.filter((word) => json.includes(word));
}
