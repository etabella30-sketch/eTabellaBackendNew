import {
    CardKeyDb, CardKeyRefusal, CardKeyRules, cardKeyRefused, cardMemberKeyRefusal,
} from './card-key-check';

/**
 * Presentation card (plan docs/superpowers/plans/2026-12-13-presentation-card.md in the front-end repo, owner D1-D5
 * and D7 (a), D6 (b)): the 7 keys, the refusal sentences (the front end's core/auth/presentation-card.ts, word for word)
 * and the check the coreapi and realtime-server participant routes ask (the shared card-key-check.ts).
 *
 *  - D3 (a): View participants (CT) and Open Master Index as presenter (PT) follow only their old code's switch rule.
 *  - Add, edit and delete participant and Create role or organisation also need CT by that rule (the screens put them
 *    behind View participants), on top of their own key.
 *  - D1 (a): Open Master Index as presenter and Export participants have no route of their own: screen-only.
 */
export const PRES = Object.freeze({
    MASTER_INDEX: 'pres.open_master_index_as_presenter',
    VIEW: 'people.view_participants',
    ADD: 'people.add_participant',
    EDIT: 'people.edit_participant',
    DELETE: 'people.delete_participant',
    CREATE_ROLE_ORG: 'people.create_role_or_organisation',
    EXPORT: 'people.export_participants',
} as const);
export type PresKey = (typeof PRES)[keyof typeof PRES];

const P = PRES;
const no = (what: string) => `You do not have permission to ${what} in this case.`;

/** The refusal sentence of each key; the front end adds who can give access. */
export const PRES_DENIED: Readonly<Record<PresKey, string>> = Object.freeze({
    [P.MASTER_INDEX]: no('open the Master Index as presenter'),
    [P.VIEW]: no('view participants'),
    [P.ADD]: no('add participants'),
    [P.EDIT]: no('edit participants'),
    [P.DELETE]: no('delete participants'),
    [P.CREATE_ROLE_ORG]: no('create participant roles or organisations'),
    [P.EXPORT]: no('export participants'),
});

/** The participant writes that also need CT (View participants) by its switch rule. */
export const PRES_CT_KEYS: ReadonlySet<string> = new Set<string>([P.ADD, P.EDIT, P.DELETE, P.CREATE_ROLE_ORG]);

/** The Presentation card's rules for the shared check. */
export const PRES_RULES: CardKeyRules = Object.freeze({
    denied: PRES_DENIED,
    oldCodeOf: Object.freeze({ [P.VIEW]: 'CT', [P.MASTER_INDEX]: 'PT' }),
    alsoNeeds: (key: string) => (PRES_CT_KEYS.has(key) ? 'CT' : undefined),
});

export const presKeyRefused = (key: string): CardKeyRefusal => cardKeyRefused(PRES_RULES, key);

/** null when every key is allowed for a member of the case; a person with no active team row keeps today's rule. */
export function presMemberKeyRefusal(db: CardKeyDb, nCaseid: unknown, nUserid: unknown, keys: readonly string[]): Promise<CardKeyRefusal | null> {
    return cardMemberKeyRefusal(db, PRES_RULES, nCaseid, nUserid, keys);
}
