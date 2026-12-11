import {
  CASES_LIST_AUDIENCE_SQL, DOCLINK_OWNER_SESSION_ASSIGNED_SQL, DOCUMENT_SESSION_ASSIGNED_SQL, FACT_OWNER_SESSION_ASSIGNED_SQL,
  QUICK_MARK_OWNER_SESSION_ASSIGNED_SQL, SAVED_SEARCH_OWNER_SESSION_ASSIGNED_SQL, TASKS_OWNED_SQL, WEBLINK_OWNER_SESSION_ASSIGNED_SQL,
} from './case-membership';
import { CASE_OBJECTS_ACCESS_SQL } from './case-object-change';

/*
 * Task 26 (controller ruling 2026-12-06): the remaining C1 routes take Task 20 fix round 3 B2's rule, own-work exception
 * included. The new own-work texts are the DocLink text over another table: the same owner test (the object's own
 * "nUserid") and the FACT text's assignment clause, verbatim, so none can drift from the rule the owner approved.
 */

const norm = (sql: string) => sql.replace(/\s+/g, ' ').trim();
/** The assignment EXISTS of a text, up to and including its ended test. */
const ASSIGNMENT = /EXISTS \(SELECT 1 FROM "RSessionMaster" r JOIN "RSessionDetail" d ON d\."nSesid" = r\."nSesid" WHERE [^]*?NOT public\.et_case_access_ended\([^)]*\)\)/;
const listClause = () => norm(CASES_LIST_AUDIENCE_SQL).match(ASSIGNMENT)![0];
const docOwnerTest = () => norm(DOCLINK_OWNER_SESSION_ASSIGNED_SQL).match(/\(dm\."nUserid" = \$1::uuid AND EXISTS [^]*\) AS "bOwnerAssigned"/)![0];

const OWNER_TEXTS: Array<[string, string, string, string, string]> = [
  // name, text, alias, table, id column
  ['QUICK_MARK_OWNER_SESSION_ASSIGNED_SQL', QUICK_MARK_OWNER_SESSION_ASSIGNED_SQL, 'h', 'RHighlights', 'nHid'],
  ['WEBLINK_OWNER_SESSION_ASSIGNED_SQL', WEBLINK_OWNER_SESSION_ASSIGNED_SQL, 'w', 'WebMaster', 'nWebid'],
  ['SAVED_SEARCH_OWNER_SESSION_ASSIGNED_SQL', SAVED_SEARCH_OWNER_SESSION_ASSIGNED_SQL, 'ss', 'SavedSearch', 'nSearchid'],
];

describe.each(OWNER_TEXTS)('%s (Task 26 own-work exception)', (_name, sql, alias, table, idCol) => {
  const text = norm(sql);

  it("reuses the session-list rule's assignment path verbatim (case = the object's case, caller = $1)", () => {
    expect(text.match(ASSIGNMENT)?.[0]).toBe(listClause().split('c.id').join(`${alias}."nCaseid"`).split('$2').join('$1::uuid'));
  });

  it('is the DocLink text over its own table: same owner test, one row per object of a case in $2', () => {
    const owner = text.match(new RegExp(`\\(${alias}\\."nUserid" = \\$1::uuid AND EXISTS [^]*\\) AS "bOwnerAssigned"`))?.[0];
    expect(owner).toBe(docOwnerTest().split('dm."').join(`${alias}."`));
    expect(text.startsWith(`SELECT ${alias}."${idCol}"::text AS "nRefid", ${alias}."nCaseid"::text AS "nCaseid", (`)).toBe(true);
    expect(text.endsWith(`AS "bOwnerAssigned" FROM "${table}" ${alias} WHERE ${alias}."${idCol}" = ANY($2::uuid[]) AND ${alias}."nCaseid" IS NOT NULL`)).toBe(true);
    expect(text).not.toContain('TeamRelation');
    expect(text).not.toMatch(/\$\{/);
  });

  it("resolves the same case column as the kind's CASE_OBJECTS_ACCESS_SQL resolver", () => {
    const kind = { RHighlights: 'quickMark', WebMaster: 'webLink', SavedSearch: 'savedSearch' }[table] as keyof typeof CASE_OBJECTS_ACCESS_SQL;
    expect(norm(CASE_OBJECTS_ACCESS_SQL[kind])).toContain(`FROM "${table}" ${alias} WHERE ${alias}."${idCol}" = i.id LIMIT 1`);
  });
});

describe('DOCUMENT_SESSION_ASSIGNED_SQL (assign routes: the caller\'s own rows on documents)', () => {
  const text = norm(DOCUMENT_SESSION_ASSIGNED_SQL);

  it("reuses the session-list rule's assignment path verbatim over the document's case", () => {
    expect(text.match(ASSIGNMENT)?.[0]).toBe(listClause().split('c.id').join('t."nCaseid"').split('$2').join('$1::uuid'));
  });

  it("resolves the document's case with CASE_OBJECTS_ACCESS_SQL.document's resolver, word for word", () => {
    const resolver = norm(CASE_OBJECTS_ACCESS_SQL.document).match(/LEFT JOIN LATERAL \((SELECT s\."nCaseid" FROM "BundleDetail" [^]*? LIMIT 1)\) t ON true/)?.[1];
    expect(resolver).toBeDefined();
    expect(text).toContain(`JOIN LATERAL (${resolver}) t ON t."nCaseid" IS NOT NULL`);
    expect(text).toMatch(/^SELECT i\.id::text AS "nRefid", t\."nCaseid"::text AS "nCaseid", \(EXISTS /);
    expect(text).toContain('FROM unnest($2::uuid[]) AS i(id)');
    // No owner column and no team test: the assign SPs only touch rows with "nUserid" = the caller.
    expect(text).not.toContain('TeamRelation');
    expect(text).not.toContain('"nUserid" = $1::uuid AND EXISTS');
  });
});

describe('TASKS_OWNED_SQL (assign/viewTask under the own-work exception)', () => {
  it("keeps the tasks among $2 whose owner (TaskMaster.\"nUserid\", et_assign_task_list's owner test) is the caller $1", () => {
    expect(norm(TASKS_OWNED_SQL)).toBe('SELECT t."nTaskid"::text AS "nTaskid" FROM "TaskMaster" t WHERE t."nTaskid" = ANY($2::uuid[]) AND t."nUserid" = $1::uuid');
  });
});

describe('the existing owner texts are unchanged by Task 26', () => {
  it('FACT and DocLink texts still carry the same assignment clause', () => {
    expect(norm(FACT_OWNER_SESSION_ASSIGNED_SQL).match(ASSIGNMENT)?.[0]).toBe(listClause().split('c.id').join('f."nCaseid"').split('$2').join('$1::uuid'));
    expect(norm(DOCLINK_OWNER_SESSION_ASSIGNED_SQL).match(ASSIGNMENT)?.[0]).toBe(listClause().split('c.id').join('dm."nCaseid"').split('$2').join('$1::uuid'));
  });
});
