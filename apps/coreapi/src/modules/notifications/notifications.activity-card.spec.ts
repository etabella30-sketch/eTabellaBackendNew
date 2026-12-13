import { ACT } from '@app/global/utility/module-permission/activity-keys';
import { VIEW_CASE_KEY } from '@app/global/utility/module-permission/case-keys';
import { DISMISS_SQL, INBOX_SQL, SEEN_SQL, TARGET_SQL, VISIBLE_NOTIFICATIONS } from './notifications.query';
import { ACTIVITY_FEED } from '../../services/user-dashboard/activity-feed.query';

/*
 * Activity and notifications card, Task S2 (plan docs/superpowers/plans/2026-12-13-activity-and-notifications-card.md
 * in the front-end repo). The SQL itself runs in a scratch Postgres (see the task's notes); here its text is pinned.
 *  - D2 (a): Use notification inbox filters the server inbox per case: list, count, open, seen and dismiss all read the
 *    same `visible` set. A notice of a case where the key is off is left out, whether the case is the notice's own
 *    nCaseid or the case its target resolves to; a notice with no case at all is always shown.
 *  - D6 (a): the dashboard feed lists only cases where View case activity AND View case are on.
 */

const allows = (key: string) => `public.et_my_case_allows(e."nCaseid", $1::uuid, '${key}')`;

describe('Activity card: the notification inbox per case (D2 a)', () => {
    it('the inbox key is asked once per case the caller is in (eligible_cases)', () => {
        expect(VISIBLE_NOTIFICATIONS).toContain(allows(ACT.INBOX));
        expect(VISIBLE_NOTIFICATIONS).toMatch(/WITH eligible_cases AS MATERIALIZED \(\s*SELECT e\."nCaseid" FROM \(\s*SELECT DISTINCT c\."nCaseid"/);
    });

    it('a notice whose target resolves to a case is kept only where the key is on (one check per distinct case)', () => {
        expect(VISIBLE_NOTIFICATIONS).toContain(`inbox_cases AS MATERIALIZED (`);
        expect(VISIBLE_NOTIFICATIONS).toContain(
            `SELECT d."caseId" FROM (SELECT DISTINCT "caseId" FROM resolved_notices WHERE "caseId" IS NOT NULL) d`);
        expect(VISIBLE_NOTIFICATIONS).toContain(`WHERE public.et_my_case_allows(d."caseId", $1::uuid, '${ACT.INBOX}')`);
        expect(VISIBLE_NOTIFICATIONS).toContain(
            `visible AS MATERIALIZED (SELECT * FROM resolved_notices WHERE "caseId" IS NULL OR "caseId" IN (SELECT "caseId" FROM inbox_cases))`);
    });

    it('a notice with no case passes the case filter (D2: no-case rows are always shown)', () => {
        expect(VISIBLE_NOTIFICATIONS).toContain(`AND (n."nCaseid" IS NULL OR n."nCaseid" IN (SELECT "nCaseid" FROM eligible_cases))`);
        expect(VISIBLE_NOTIFICATIONS).toContain(`"caseId" IS NULL OR`);
    });

    it.each([['INBOX_SQL', INBOX_SQL], ['TARGET_SQL', TARGET_SQL], ['SEEN_SQL', SEEN_SQL], ['DISMISS_SQL', DISMISS_SQL]])(
        '%s reads the filtered set', (_n, sql) => {
            expect(sql).toContain(`'${ACT.INBOX}'`);
            expect(sql).toContain('inbox_cases');
            expect(sql).toMatch(/FROM visible/);
        });
});

describe('Activity card: the dashboard feed (D6 a)', () => {
    it('my_cases keeps only cases where View case activity and View case are on', () => {
        expect(ACTIVITY_FEED).toContain(allows(ACT.VIEW));
        expect(ACTIVITY_FEED).toContain(allows(VIEW_CASE_KEY));
        expect(ACTIVITY_FEED).toMatch(/WITH RECURSIVE my_cases AS \(\s*SELECT e\."nCaseid", e\."cCasename" FROM \(\s*SELECT DISTINCT c\."nCaseid", c\."cCasename"/);
    });
});
