import { RT, RT_DENIED, RT_RULES, rtKeyRefused, rtMemberKeyRefusal } from './realtime-keys';

const CASE = '11111111-1111-4111-8111-111111111111';
const USER = '22222222-2222-4222-8222-222222222222';

describe('Realtime card keys', () => {
    it('the 7 keys shown on the role pages', () => {
        expect(Object.values(RT)).toEqual([
            'rt.view_live_feed', 'rt.quick_mark', 'rt.mark_in_realtime', 'rt.compare_with_another_day',
            'rt.search_and_word_index', 'rt.open_referenced_documents', 'rt.acknowledge_warnings',
        ]);
    });

    it('a sentence for every key, word for word with the front end (core/auth/realtime-card.ts)', () => {
        expect(RT_DENIED).toEqual({
            [RT.LIVE_FEED]: 'You do not have access to Realtime in this case.',
            [RT.QUICK_MARK]: 'You do not have permission to use Quick Mark in this case.',
            [RT.MARK]: 'You do not have permission to mark in Realtime in this case.',
            [RT.COMPARE]: 'You do not have permission to compare with another day in this case.',
            [RT.SEARCH]: 'You do not have permission to use Search and Word Index in this case.',
            [RT.OPEN_DOCS]: 'You do not have permission to open referenced documents in this case.',
            [RT.ACK_WARNINGS]: 'You do not have permission to acknowledge warnings in this case.',
        });
    });

    it('Open the live feed follows only its old code RT (switch rule, D3); no key needs another old code', () => {
        expect(RT_RULES.oldCodeOf).toEqual({ [RT.LIVE_FEED]: 'RT' });
        for (const key of Object.values(RT)) expect(RT_RULES.alsoNeeds(key)).toBeUndefined();
    });

    it('a refusal is the flat 403 with the key and its sentence', () => {
        expect(rtKeyRefused(RT.QUICK_MARK)).toEqual({
            status: 403,
            body: { msg: -1, value: RT_DENIED[RT.QUICK_MARK], message: RT_DENIED[RT.QUICK_MARK], cCode: 'permission_denied', cKey: RT.QUICK_MARK },
        });
    });

    it('RT denied and its switch on refuses the live feed; denied with the switch off lets it through', async () => {
        const db = (enforced: string[]) => ({
            rowQuery: jest.fn(async (text: string) => (/"TeamRelation"/.test(text) ? { success: true, data: [{ ok: true }] } : { success: true, data: [{ ok: true }] })),
            executeRef: jest.fn(async () => ({ success: true, data: [[{ jPermission: ['RT'], jEnforced: enforced }]] })),
        }) as any;
        expect(await rtMemberKeyRefusal(db(['RT']), CASE, USER, [RT.LIVE_FEED])).toEqual(rtKeyRefused(RT.LIVE_FEED));
        expect(await rtMemberKeyRefusal(db([]), CASE, USER, [RT.LIVE_FEED])).toBeNull();
    });

    it('a person with no active team row in the case keeps today\'s rule (not asked)', async () => {
        const db = {
            rowQuery: jest.fn(async (text: string) => (/"TeamRelation"/.test(text) ? { success: true, data: [{ ok: false }] } : { success: true, data: [{ ok: false }] })),
            executeRef: jest.fn(),
        } as any;
        expect(await rtMemberKeyRefusal(db, CASE, USER, [RT.QUICK_MARK])).toBeNull();
        expect(db.rowQuery).toHaveBeenCalledTimes(1);
    });
});
