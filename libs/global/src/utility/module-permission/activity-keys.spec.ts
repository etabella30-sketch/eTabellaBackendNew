import { ForbiddenException, HttpException, ServiceUnavailableException } from '@nestjs/common';
import { ACT, ACT_ALLOWED_CASES_SQL, ACT_DENIED, ACT_RULES, actAllowedCases, actKeyRefused, assertActKey } from './activity-keys';
import { CASE_KEY_SQL } from './case-keys';
import { ACTIVE_MEMBER_SQL } from './card-key-check';

const CASE_A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const CASE_B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const USER = '22222222-2222-4222-8222-222222222222';

/** A database where `on` lists `${case}|${key}` that are on and `members` the cases the user is an active member of. */
const fakeDb = (on: string[], members: string[] = [CASE_A, CASE_B], down = false) => ({
    rowQuery: jest.fn(async (text: string, p: any[]) => {
        if (down) return { success: false, error: 'db down' };
        if (text === ACTIVE_MEMBER_SQL) return { success: true, data: [{ ok: members.includes(p[0]) }] };
        if (text === CASE_KEY_SQL) return { success: true, data: [{ ok: on.includes(`${p[0]}|${p[2]}`) }] };
        if (text === ACT_ALLOWED_CASES_SQL) {
            return { success: true, data: (p[1] as string[]).filter((c) => on.includes(`${c}|${p[2]}`)).map((c) => ({ nCaseid: c })) };
        }
        return { success: false, error: 'unexpected SQL' };
    }),
    executeRef: jest.fn(),
});

const thrown = async (p: Promise<unknown>): Promise<HttpException> => {
    try {
        await p;
    } catch (e) {
        return e as HttpException;
    }
    throw new Error('did not throw');
};

describe('Activity and notifications card keys', () => {
    it('the 2 keys shown on the role pages', () => {
        expect(Object.values(ACT)).toEqual(['act.view_case_activity', 'act.use_notification_inbox']);
    });

    it('a sentence for each key, word for word with the front end (core/auth/activity-card.ts)', () => {
        expect(ACT_DENIED).toEqual({
            [ACT.VIEW]: 'You do not have permission to view case activity in this case.',
            [ACT.INBOX]: 'You do not have permission to use the notification inbox in this case.',
        });
    });

    it('no key has an old code and none needs one', () => {
        expect(ACT_RULES.oldCodeOf).toEqual({});
        for (const key of Object.values(ACT)) expect(ACT_RULES.alsoNeeds(key)).toBeUndefined();
    });

    it('a refusal is the flat 403 with the key and its sentence', () => {
        expect(actKeyRefused(ACT.VIEW)).toEqual({
            status: 403,
            body: { msg: -1, value: ACT_DENIED[ACT.VIEW], message: ACT_DENIED[ACT.VIEW], cCode: 'permission_denied', cKey: ACT.VIEW },
        });
    });

    describe('assertActKey (a route in the named case)', () => {
        it('passes when the key is on in the case', async () => {
            await expect(assertActKey(fakeDb([`${CASE_A}|${ACT.VIEW}`]), USER, CASE_A, ACT.VIEW)).resolves.toBeUndefined();
        });

        it('refuses with 403, the key and its sentence when it is off', async () => {
            const e = await thrown(assertActKey(fakeDb([]), USER, CASE_A, ACT.VIEW));
            expect(e).toBeInstanceOf(ForbiddenException);
            expect(e.getResponse()).toEqual(actKeyRefused(ACT.VIEW).body);
        });

        it('answers 503 when the key cannot be read (fails closed)', async () => {
            const e = await thrown(assertActKey(fakeDb([], [CASE_A], true), USER, CASE_A, ACT.VIEW));
            expect(e).toBeInstanceOf(ServiceUnavailableException);
        });

        it('a person with no active team row keeps today\'s rule (the route\'s own checks decide)', async () => {
            await expect(assertActKey(fakeDb([], []), USER, CASE_A, ACT.VIEW)).resolves.toBeUndefined();
        });

        it('a case id that is not one is refused (no key read)', async () => {
            const db = fakeDb([`${CASE_A}|${ACT.VIEW}`]);
            const e = await thrown(assertActKey(db, USER, 'not-a-case', ACT.VIEW));
            expect(e).toBeInstanceOf(ForbiddenException);
            expect(db.rowQuery).not.toHaveBeenCalled();
        });
    });

    describe('actAllowedCases (a list of cases, one query)', () => {
        it('keeps only the cases where the key is on, in the order given', async () => {
            const db = fakeDb([`${CASE_B}|${ACT.VIEW}`]);
            await expect(actAllowedCases(db, USER, [CASE_A, CASE_B], ACT.VIEW)).resolves.toEqual(new Set([CASE_B]));
            expect(db.rowQuery).toHaveBeenCalledTimes(1);
        });

        it('no cases: no query, an empty set', async () => {
            const db = fakeDb([]);
            await expect(actAllowedCases(db, USER, [], ACT.VIEW)).resolves.toEqual(new Set());
            expect(db.rowQuery).not.toHaveBeenCalled();
        });

        it("'down' when the read fails (the caller fails closed)", async () => {
            await expect(actAllowedCases(fakeDb([], [], true), USER, [CASE_A], ACT.VIEW)).resolves.toBe('down');
        });

        it('ignores ids that are not case ids', async () => {
            const db = fakeDb([`${CASE_A}|${ACT.VIEW}`]);
            await expect(actAllowedCases(db, USER, [CASE_A, 'x', null], ACT.VIEW)).resolves.toEqual(new Set([CASE_A]));
            expect(db.rowQuery.mock.calls[0][1][1]).toEqual([CASE_A]);
        });
    });
});
