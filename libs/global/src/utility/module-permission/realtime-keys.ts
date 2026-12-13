import {
    CardKeyDb, CardKeyRefusal, CardKeyRules, cardKeyRefused, cardMemberKeyRefusal,
} from './card-key-check';

/**
 * Realtime card (plan docs/superpowers/plans/2026-12-13-realtime-card.md in the front-end repo, owner D1-D8 (a)): the 7
 * keys shown on the role pages, the refusal sentences (the front end's core/auth/realtime-card.ts, word for word) and
 * the check realtime-server asks (the shared card-key-check.ts).
 *
 *  - D3 (a): Open the live feed (old code RT) follows only its old code's switch rule.
 *  - D1 (a): Compare with another day, Search and Word Index and Open referenced documents have no route of their own:
 *    screen-only. The 10 Realtime keys hidden on the role pages are not checked (super admin functions today).
 */
export const RT = Object.freeze({
    LIVE_FEED: 'rt.view_live_feed',
    QUICK_MARK: 'rt.quick_mark',
    MARK: 'rt.mark_in_realtime',
    COMPARE: 'rt.compare_with_another_day',
    SEARCH: 'rt.search_and_word_index',
    OPEN_DOCS: 'rt.open_referenced_documents',
    ACK_WARNINGS: 'rt.acknowledge_warnings',
} as const);
export type RtKey = (typeof RT)[keyof typeof RT];

const no = (what: string) => `You do not have permission to ${what} in this case.`;

/** The refusal sentence of each key; the front end adds who can give access. */
export const RT_DENIED: Readonly<Record<RtKey, string>> = Object.freeze({
    [RT.LIVE_FEED]: 'You do not have access to Realtime in this case.',
    [RT.QUICK_MARK]: no('use Quick Mark'),
    [RT.MARK]: no('mark in Realtime'),
    [RT.COMPARE]: no('compare with another day'),
    [RT.SEARCH]: no('use Search and Word Index'),
    [RT.OPEN_DOCS]: no('open referenced documents'),
    [RT.ACK_WARNINGS]: no('acknowledge warnings'),
});

/** The Realtime card's rules for the shared check. */
export const RT_RULES: CardKeyRules = Object.freeze({
    denied: RT_DENIED,
    oldCodeOf: Object.freeze({ [RT.LIVE_FEED]: 'RT' }),
    alsoNeeds: () => undefined,
});

export const rtKeyRefused = (key: string): CardKeyRefusal => cardKeyRefused(RT_RULES, key);

/** null when every key is allowed for a member of the case; a person with no active team row keeps today's rule. */
export function rtMemberKeyRefusal(db: CardKeyDb, nCaseid: unknown, nUserid: unknown, keys: readonly string[]): Promise<CardKeyRefusal | null> {
    return cardMemberKeyRefusal(db, RT_RULES, nCaseid, nUserid, keys);
}
