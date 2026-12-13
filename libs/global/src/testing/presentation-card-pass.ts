import { ACTIVE_MEMBER_SQL } from '../utility/module-permission/card-key-check';
import { CASE_KEY_SQL } from '../utility/module-permission/case-keys';
import { PresRefKind, presRefCasesSql } from '../utility/module-permission/presentation-card-check';

type RowQuery = (sql: string, params: any[]) => Promise<any>;

/**
 * For HTTP specs that boot ContactModule's (or WorkspaceModule's) real wiring to test another rule (V7, Task 20): the
 * Presentation card's own reads answer "member, key on, no stored case", so the card lets every request through and the
 * spec tests only its own rule. The card's refusals are proven in modules/presentation-card/*.spec.ts. Every other
 * query goes to the spec's own rowQuery, unchanged.
 */
export function passPresentationCard(rowQuery: RowQuery): RowQuery {
    const refSql = (['contact', 'company', 'contactRole'] as PresRefKind[]).map(presRefCasesSql);
    return async (sql: string, params: any[]) => {
        if (sql === CASE_KEY_SQL || sql === ACTIVE_MEMBER_SQL) return { success: true, data: [{ ok: true }] };
        if (refSql.includes(sql)) return { success: true, data: [] };
        return rowQuery(sql, params);
    };
}
