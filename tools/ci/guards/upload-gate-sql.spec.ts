import * as fs from 'fs';
import * as path from 'path';
import { UPLOAD_ROUTE_ACCESS_SQL } from 'apps/coreapi/src/controllers/upload/upload-access';
import { UPLOAD_JOBS_ACCESS_SQL } from 'apps/upload/src/auth/upload-access';

/*
 * assets/sql-migrations/2026-12-05c_upload_gate_sql.test.sql runs the case-access SQL of the upload routes (SEC-U1)
 * on a scratch Postgres. It carries copies of the statements, so this guard fails when an app's statement and the
 * copy differ: regenerate the test file after changing either statement.
 */
const FILE = path.resolve(__dirname, '..', '..', '..', 'assets', 'sql-migrations', '2026-12-05c_upload_gate_sql.test.sql');

const STATEMENTS: Record<string, string> = { UPLOAD_ROUTE_ACCESS_SQL, UPLOAD_JOBS_ACCESS_SQL };

const norm = (s: string) => s.replace(/\r\n/g, '\n');

describe('2026-12-05c_upload_gate_sql.test.sql', () => {
    const text = norm(fs.readFileSync(FILE, 'utf8'));
    const copies = new Map([...text.matchAll(/INSERT INTO upload_gate_sql VALUES \('([A-Z_]+)', \$sql\$([\s\S]*?)\$sql\$\);/g)]
        .map((m) => [m[1], m[2]] as const));

    it('carries a copy of both upload gate statements, and no other', () => {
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

    it('covers the inactive-row, inactive-account, inactive-admin and two-case cases for both statements', () => {
        for (const label of ['inactive TeamRelation row', 'active row, inactive account', 'global admin with an inactive account', 'TeamRelation row with no status']) {
            expect(text).toContain(`UPLOAD_ROUTE_ACCESS_SQL: ${label}`);
            expect(text).toContain(`UPLOAD_JOBS_ACCESS_SQL: ${label}`);
        }
        expect(text).toContain('UPLOAD_ROUTE_ACCESS_SQL: case of one case, section of another (two cases)');
        expect(text).toContain('UPLOAD_JOBS_ACCESS_SQL: member, jobs of two cases');
    });
});
