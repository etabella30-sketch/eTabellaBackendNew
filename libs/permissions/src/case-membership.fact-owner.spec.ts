import { CASES_LIST_AUDIENCE_SQL, FACT_OWNER_SESSION_ASSIGNED_SQL } from './case-membership';

/*
 * Task 20 fix round 2 (B1; owner 2026-12-05 "Yes, own FACTs"): navigation/sharedusers 'F' also serves the FACT's
 * OWNER (FactMaster."nUserid", the owner test of et_fact_permissions) when they are assigned to a session of the FACT's
 * case. "Assigned" is not a new notion: it is the assignment path of fix round 1's session-list rule,
 * CASES_LIST_AUDIENCE_SQL (a non-deleted session of the case with an RSessionDetail row for the caller, whose access to
 * the case has not ended), word for word with the case and caller swapped in. Pinned here so the two cannot drift.
 */

const norm = (sql: string) => sql.replace(/\s+/g, ' ').trim();
/** The assignment EXISTS of a text, up to and including its ended test. */
const ASSIGNMENT = /EXISTS \(SELECT 1 FROM "RSessionMaster" r JOIN "RSessionDetail" d ON d\."nSesid" = r\."nSesid" WHERE [^]*?NOT public\.et_case_access_ended\([^)]*\)\)/;

describe('FACT_OWNER_SESSION_ASSIGNED_SQL (sharedusers F: own FACT, session-assigned)', () => {
  it("reuses the session-list rule's assignment path verbatim (case = the FACT's case, caller = $1)", () => {
    const listClause = norm(CASES_LIST_AUDIENCE_SQL).match(ASSIGNMENT)?.[0];
    const factClause = norm(FACT_OWNER_SESSION_ASSIGNED_SQL).match(ASSIGNMENT)?.[0];
    expect(listClause).toBeDefined();
    expect(factClause).toBe(listClause!.split('c.id').join('f."nCaseid"').split('$2').join('$1::uuid'));
  });

  it('asks ownership from the FACT row (FactMaster."nUserid" = the caller), for the one FACT in $2, with a case', () => {
    const text = norm(FACT_OWNER_SESSION_ASSIGNED_SQL);
    expect(text).toMatch(/^SELECT f\."nCaseid"::text AS "nCaseid", \(f\."nUserid" = \$1::uuid AND EXISTS /);
    expect(text).toMatch(/\) AS "bOwnerAssigned" FROM "FactMaster" f WHERE f\."nFSid" = \$2::uuid AND f\."nCaseid" IS NOT NULL LIMIT 1$/);
    // No team test: this path is for a caller with no active team row; the team paths stay in CASE_OBJECTS_ACCESS_SQL.
    expect(text).not.toContain('TeamRelation');
    expect(text).not.toMatch(/\$\{/);
  });
});
