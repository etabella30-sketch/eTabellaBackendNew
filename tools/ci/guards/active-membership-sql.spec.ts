import { KEY_CASE_ACCESS_SQL } from '@app/global/utility/filesystem/case-file-access';
import { CASE_ACCESS_ADMIN_SQL } from '@app/global/case-access/case-access-assert';
import { ACTIVE_CASE_MEMBER_SQL } from '@app/permissions';
import { CASE_ACCESS_SQL, KEY_DOCUMENT_ACCESS_SQL, KEY_DOCUMENT_CASES_SQL, KEY_OWN_CASES_SQL } from 'apps/download/src/auth/download-access';
import { JOB_ACCESS_SQL } from 'apps/downloadapi/src/auth/job-access';
import {
    DATA_EXPORT_READ_ACCESS_SQL, DATA_EXPORT_RERUN_ACCESS_SQL, EXPORT_KEY_ACCESS_SQL, EXPORT_RERUN_ACCESS_SQL,
} from 'apps/export/src/auth/export-access';

/*
 * G2 / S2b: the access SQL of download, downloadapi, export, coreapi caseactivity and the shared admin look-up counts
 * only ACTIVE memberships of ACTIVE accounts, and a global admin only while the admin's account is active:
 *   - every "TeamRelation" <t> carries <t>."cStatus" = 'A' and joins "UserMaster" <um> ON <um>."nUserid" = <t>."nUserid"
 *     AND <um>."cStatus" = 'A' (before the next "TeamRelation");
 *   - every u."isAdmin" = true is followed by AND u."cStatus" = 'A'.
 * Returned columns stay as they were (callers read them by name).
 */
const GATES: Record<string, { sql: string; members: number; admins: number; columns: string[] }> = {
    KEY_CASE_ACCESS_SQL: { sql: KEY_CASE_ACCESS_SQL, members: 1, admins: 1, columns: ['nCaseid', 'bAllowed', 'bAdmin', 'aCases'] },
    CASE_ACCESS_SQL: { sql: CASE_ACCESS_SQL, members: 1, admins: 1, columns: ['bAllowed'] },
    KEY_DOCUMENT_ACCESS_SQL: { sql: KEY_DOCUMENT_ACCESS_SQL, members: 1, admins: 0, columns: ['bAllowed', 'aCases'] },
    KEY_OWN_CASES_SQL: { sql: KEY_OWN_CASES_SQL, members: 1, admins: 0, columns: ['nCaseid', 'bMember'] },
    KEY_DOCUMENT_CASES_SQL: { sql: KEY_DOCUMENT_CASES_SQL, members: 1, admins: 0, columns: ['nCaseid'] },
    JOB_ACCESS_SQL: { sql: JOB_ACCESS_SQL, members: 1, admins: 2, columns: ['bAllowed', 'bAdmin', 'nCaseid'] },
    EXPORT_KEY_ACCESS_SQL: { sql: EXPORT_KEY_ACCESS_SQL, members: 2, admins: 2, columns: ['bAllowed', 'bAdmin', 'aCases'] },
    EXPORT_RERUN_ACCESS_SQL: { sql: EXPORT_RERUN_ACCESS_SQL, members: 1, admins: 2, columns: ['bAllowed', 'bAdmin', 'nCaseid'] },
    DATA_EXPORT_RERUN_ACCESS_SQL: { sql: DATA_EXPORT_RERUN_ACCESS_SQL, members: 1, admins: 2, columns: ['bAllowed', 'bAdmin', 'nCaseid'] },
    DATA_EXPORT_READ_ACCESS_SQL: { sql: DATA_EXPORT_READ_ACCESS_SQL, members: 1, admins: 2, columns: ['bAllowed', 'bAdmin', 'nCaseid'] },
    CASE_ACCESS_ADMIN_SQL: { sql: CASE_ACCESS_ADMIN_SQL, members: 0, admins: 1, columns: ['bAdmin'] },
    ACTIVE_CASE_MEMBER_SQL: { sql: ACTIVE_CASE_MEMBER_SQL, members: 1, admins: 0, columns: [] },
};

const esc = (s: string) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

/** The text from each "TeamRelation" reference to the next one (or the end), with the reference's alias. */
function memberSegments(sql: string): Array<{ alias: string; text: string }> {
    const starts = [...sql.matchAll(/"TeamRelation" (\w+)/g)];
    return starts.map((m, i) => ({ alias: m[1], text: sql.slice(m.index!, i + 1 < starts.length ? starts[i + 1].index : sql.length) }));
}

describe('access SQL counts only active memberships and active accounts (G2)', () => {
    it.each(Object.keys(GATES))('%s: every TeamRelation reference needs an active row and an active account', (name) => {
        const { sql, members } = GATES[name];
        const segments = memberSegments(sql);
        expect(segments).toHaveLength(members);
        for (const { alias, text } of segments) {
            expect(text).toContain(`${alias}."cStatus" = 'A'`);
            expect(text).toMatch(new RegExp(`JOIN "UserMaster" (\\w+) ON \\1\\."nUserid" = ${esc(alias)}\\."nUserid" AND \\1\\."cStatus" = 'A'`));
        }
    });

    it.each(Object.keys(GATES))('%s: a global admin counts only with an active account', (name) => {
        const { sql, admins } = GATES[name];
        expect(sql.match(/u\."isAdmin" = true/g) ?? []).toHaveLength(admins);
        expect(sql.match(/u\."isAdmin" = true AND u\."cStatus" = 'A'/g) ?? []).toHaveLength(admins);
    });

    it.each(Object.keys(GATES))('%s: returns the same columns as before', (name) => {
        const { sql, columns } = GATES[name];
        expect([...new Set([...sql.matchAll(/ AS "(\w+)"/g)].map((m) => m[1]))].sort()).toEqual([...new Set(columns)].sort());
    });
});
