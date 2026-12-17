import * as fs from 'fs';
import * as path from 'path';
import { KEY_CASE_ACCESS_SQL, KEY_DOCUMENT_ACCESS_SQL } from 'apps/download/src/auth/download-access';
import { JOB_ACCESS_SQL } from 'apps/downloadapi/src/auth/job-access';
import {
    DATA_EXPORT_READ_ACCESS_SQL, DATA_EXPORT_RERUN_ACCESS_SQL, EXPORT_KEY_ACCESS_SQL, EXPORT_RERUN_ACCESS_SQL,
} from 'apps/export/src/auth/export-access';

/*
 * assets/sql-migrations/2026-12-05b_ed_gate_sql.test.sql runs the access-gate SQL the Export / Download (ED) check
 * reads ("bAllowed", "bAdmin", "aCases" / "nCaseid") on a scratch Postgres. It carries copies of the statements, so
 * this guard fails when an app's statement and the copy differ: regenerate the test file after changing a gate's SQL.
 */
const FILE = path.resolve(__dirname, '..', '..', '..', 'assets', 'sql-migrations', '2026-12-05b_ed_gate_sql.test.sql');

const STATEMENTS: Record<string, string> = {
    KEY_CASE_ACCESS_SQL, KEY_DOCUMENT_ACCESS_SQL, JOB_ACCESS_SQL, EXPORT_KEY_ACCESS_SQL, EXPORT_RERUN_ACCESS_SQL,
    DATA_EXPORT_RERUN_ACCESS_SQL, DATA_EXPORT_READ_ACCESS_SQL,
};

const norm = (s: string) => s.replace(/\r\n/g, '\n');

describe('2026-12-05b_ed_gate_sql.test.sql', () => {
    const text = norm(fs.readFileSync(FILE, 'utf8'));
    const copies = new Map([...text.matchAll(/INSERT INTO ed_gate_sql VALUES \('([A-Z_]+)', \$sql\$([\s\S]*?)\$sql\$\);/g)]
        .map((m) => [m[1], m[2]] as const));

    it('carries a copy of every gate statement the ED check reads, and no other', () => {
        expect([...copies.keys()].sort()).toEqual(Object.keys(STATEMENTS).sort());
    });

    it.each(Object.keys(STATEMENTS))('%s: the copy is the statement the app runs, verbatim', (name) => {
        expect(copies.get(name)).toBe(norm(STATEMENTS[name]));
    });

    it('refuses any database but a new etabella_scratch_roles_* one, before it creates anything', () => {
        const guard = text.indexOf("IF left(current_database(), 23) <> 'etabella_scratch_roles_' THEN");
        expect(guard).toBeGreaterThan(0);
        expect(guard).toBeLessThan(text.indexOf('CREATE '));
        expect(text).toContain('already has "UserMaster"');
    });
});
