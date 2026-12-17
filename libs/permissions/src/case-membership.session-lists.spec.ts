import { CASES_LIST_AUDIENCE_LIMIT_OFF_SQL, CASES_LIST_AUDIENCE_SQL, SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL, SESSIONS_LIST_ACCESS_SQL } from './case-membership';

/*
 * Task 20 fix round 1 (review I2, owner 2026-12-05 "Yes, refuse inactive"): the session lists (realtime-server
 * session/list, session/todaysessions, session/caselist) and the dashboard's live-session card (coreapi
 * user-dashboard/dashinfo) list a case's sessions to an ACTIVE team member (TeamRelation cStatus 'A', the test of
 * CASE_OBJECTS_ACCESS_SQL's bMember, case-object-change.ts) or to a person assigned to the session; an inactive team
 * row alone lists nothing. The texts are pinned here; realtime-server's session-list-access.spec.ts pins that they are
 * its any-status session rules with only that test added.
 */

const norm = (sql: string) => sql.replace(/\s+/g, ' ').trim();
const TEAM_CLAUSE = /EXISTS \(SELECT 1 FROM "TeamRelation" t WHERE ([^]*?) AND NOT public\.et_case_access_ended/;
const ASSIGNMENT_CLAUSE = /"RSessionDetail" d[^]*?d\."nUserid" = \$2 AND d\."dDelDt" IS NULL AND d\."bAssigned" IS TRUE AND NOT public\.et_case_access_ended/;

describe('session-list access texts', () => {
  it.each([['SESSIONS_LIST_ACCESS_SQL', SESSIONS_LIST_ACCESS_SQL], ['CASES_LIST_AUDIENCE_SQL', CASES_LIST_AUDIENCE_SQL]])(
    '%s: the team path needs an active TeamRelation row; the assignment path carries no team test; both keep the ended test',
    (_name, sql) => {
      const text = norm(sql);
      expect(text.match(TEAM_CLAUSE)?.[1]).toMatch(/t\."nUserid" = \$2 AND t\."cStatus" = 'A'$/);
      expect(text).toMatch(ASSIGNMENT_CLAUSE);
      expect(text.match(/"cStatus"/g)).toHaveLength(1);
      expect(text.match(/NOT public\.et_case_access_ended\(\$2, /g)).toHaveLength(2);
    },
  );

  it('the session text lists only sessions not deleted, by the ids in $1; the case text lists the case ids in $1', () => {
    expect(norm(SESSIONS_LIST_ACCESS_SQL)).toMatch(/^SELECT r\."nSesid" FROM "RSessionMaster" r WHERE r\."nSesid" = ANY\(\$1::uuid\[\]\) AND r\."dDelDt" IS NULL AND \(/);
    expect(norm(CASES_LIST_AUDIENCE_SQL)).toMatch(/^SELECT c\.id AS "nCaseid" FROM unnest\(\$1::uuid\[\]\) AS c\(id\) WHERE EXISTS/);
    expect(norm(CASES_LIST_AUDIENCE_SQL)).toContain('r."dDelDt" IS NULL AND d."nUserid" = $2');
  });

  // Task 20 fix round 3b (M1): realtime-server's edge-token standing check asks this text while CASE_ACCESS_ENFORCE is
  // off. It is CASES_LIST_AUDIENCE_SQL word for word with ONLY the two ended tests taken out: the active team row and
  // the assignment in a session not deleted still decide.
  it('CASES_LIST_AUDIENCE_LIMIT_OFF_SQL is CASES_LIST_AUDIENCE_SQL without its two ended tests, nothing else changed', () => {
    const withoutEnded = norm(CASES_LIST_AUDIENCE_SQL).replace(/ AND NOT public\.et_case_access_ended\(\$2, c\.id\)/g, '');
    expect(norm(CASES_LIST_AUDIENCE_LIMIT_OFF_SQL)).toBe(withoutEnded);
    expect(withoutEnded).not.toBe(norm(CASES_LIST_AUDIENCE_SQL));
    expect(CASES_LIST_AUDIENCE_LIMIT_OFF_SQL).not.toContain('et_case_access_ended');
    expect(norm(CASES_LIST_AUDIENCE_LIMIT_OFF_SQL).match(/t\."cStatus" = 'A'/g)).toHaveLength(1);
    expect(norm(CASES_LIST_AUDIENCE_LIMIT_OFF_SQL)).toContain('r."dDelDt" IS NULL AND d."nUserid" = $2');
  });

  // Task 24: realtime-server's re-check of open session rooms asks this text while CASE_ACCESS_ENFORCE is off (the
  // access limit waits for the switch; membership and assignment do not). SESSIONS_LIST_ACCESS_SQL word for word with
  // ONLY the two ended tests taken out.
  it('SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL is SESSIONS_LIST_ACCESS_SQL without its two ended tests, nothing else changed', () => {
    const withoutEnded = norm(SESSIONS_LIST_ACCESS_SQL).replace(/ AND NOT public\.et_case_access_ended\(\$2, r\."nCaseid"\)/g, '');
    expect(norm(SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL)).toBe(withoutEnded);
    expect(withoutEnded).not.toBe(norm(SESSIONS_LIST_ACCESS_SQL));
    expect(SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL).not.toContain('et_case_access_ended');
    expect(norm(SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL).match(/t\."cStatus" = 'A'/g)).toHaveLength(1);
    expect(norm(SESSIONS_LIST_ACCESS_LIMIT_OFF_SQL)).toMatch(/^SELECT r\."nSesid" FROM "RSessionMaster" r WHERE r\."nSesid" = ANY\(\$1::uuid\[\]\) AND r\."dDelDt" IS NULL AND \(/);
  });
});
