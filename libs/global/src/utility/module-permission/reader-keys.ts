import {
    ACTIVE_MEMBER_SQL, CARD_NOT_CHECKED, CardKeyDb, CardKeyRefusal, CardKeyRules, cardKeyRefused, cardKeyRefusal,
    cardMemberKeyRefusal, cardNotChecked,
} from './card-key-check';

/**
 * Reader and analysis card (plan docs/superpowers/plans/2026-12-11-reader-and-analysis-card.md in the front-end repo,
 * owner D1-D4 (a)): the 35 keys, the refusal sentences (the front end's core/auth/reader-card.ts, word for word) and the
 * check the realtime-server and coreapi routes ask before a write.
 *
 *  - A key without an old code is on when et_my_case_allows says so (a super admin, or an open case where the key is on
 *    for the person: own change, then team, then role).
 *  - D3 (a): Draw and highlight marks (AM) and Capture QFact (FDW) follow only their old code's switch rule: refused
 *    when the code is denied for the person AND its switch is on (@app/permissions isModuleBlocked). The Fact, QFact and
 *    DocLink writes FDW covers today also need FDW by that rule, on top of their own key.
 *  - A check that cannot be read refuses (503 "Try again").
 * The check itself is shared with the other cards (card-key-check.ts).
 */
export const READER = Object.freeze({
    OPEN_DOCUMENTS: 'reader.open_documents_in_the_reader',
    FIND: 'reader.find_in_document',
    COMPARE: 'reader.compare_documents',
    ADJACENT: 'reader.open_adjacent_documents',
    FOLLOW_HYPERLINKS: 'reader.follow_hyperlinks',
    ASSOCIATIONS: 'reader.view_document_associations',
    DRAW_MARKS: 'reader.draw_and_highlight_marks',
    TEAM_MARKS: 'reader.view_team_marks_in_marknav',
    CAPTURE_QFACT: 'reader.capture_qfact',
    EDIT_QFACT: 'reader.edit_qfact',
    DELETE_QFACT: 'reader.delete_qfact',
    CONVERT_QFACT: 'reader.convert_qfact_to_fact',
    CHANGE_ISSUES_MANY: 'reader.change_issues_on_many_qfacts',
    CREATE_FACT: 'reader.create_fact',
    EDIT_FACT: 'reader.edit_fact',
    DELETE_FACT: 'reader.delete_fact',
    SET_STATUS: 'reader.set_review_and_dispute_status',
    ADD_FACT_LINKS: 'reader.add_fact_links',
    COMMENT: 'reader.comment_on_facts',
    CREATE_DOCLINK: 'reader.create_doclink',
    OPEN_DOCLINK: 'reader.open_doclink',
    DELETE_DOCLINK: 'reader.delete_doclink',
    CREATE_CLAIM: 'reader.create_claim',
    EDIT_CLAIM: 'reader.edit_claim',
    DELETE_CLAIM: 'reader.delete_claim',
    CREATE_ISSUE: 'reader.create_issue',
    EDIT_ISSUE: 'reader.edit_issue',
    DELETE_ISSUE: 'reader.delete_issue',
    REORDER: 'reader.reorder_claims_and_issues',
    PIN_ISSUES: 'reader.pre_select_and_pin_issues',
    HIGHLIGHT_RANKING: 'reader.set_highlight_ranking',
    CREATE_GROUP: 'reader.create_group',
    RENAME_GROUP: 'reader.rename_group',
    DELETE_GROUP: 'reader.delete_group',
    PUT_MARKS_IN_GROUP: 'reader.put_marks_in_a_group',
} as const);
export type ReaderKey = (typeof READER)[keyof typeof READER];

const R = READER;
const no = (what: string) => `You do not have permission to ${what} in this case.`;

/** The refusal sentence of each key; the front end adds who can give access. */
export const READER_DENIED: Readonly<Record<ReaderKey, string>> = Object.freeze({
    [R.OPEN_DOCUMENTS]: no('open documents in the Reader'),
    [R.FIND]: no('find in documents'),
    [R.COMPARE]: no('compare documents'),
    [R.ADJACENT]: no('open adjacent documents'),
    [R.FOLLOW_HYPERLINKS]: no('follow hyperlinks'),
    [R.ASSOCIATIONS]: no('view document associations'),
    [R.DRAW_MARKS]: no('draw and highlight marks'),
    [R.TEAM_MARKS]: no('view team marks in MarkNav'),
    [R.CAPTURE_QFACT]: no('capture QFacts'),
    [R.EDIT_QFACT]: no('edit QFacts'),
    [R.DELETE_QFACT]: no('delete QFacts'),
    [R.CONVERT_QFACT]: no('convert QFacts to Facts'),
    [R.CHANGE_ISSUES_MANY]: no('change issues on many QFacts at once'),
    [R.CREATE_FACT]: no('create Facts'),
    [R.EDIT_FACT]: no('edit Facts'),
    [R.DELETE_FACT]: no('delete Facts'),
    [R.SET_STATUS]: no('set review and dispute status'),
    [R.ADD_FACT_LINKS]: no('add fact links'),
    [R.COMMENT]: no('comment on facts'),
    [R.CREATE_DOCLINK]: no('create DocLinks'),
    [R.OPEN_DOCLINK]: no('open DocLinks'),
    [R.DELETE_DOCLINK]: no('delete DocLinks'),
    [R.CREATE_CLAIM]: no('create claims'),
    [R.EDIT_CLAIM]: no('edit claims'),
    [R.DELETE_CLAIM]: no('delete claims'),
    [R.CREATE_ISSUE]: no('create issues'),
    [R.EDIT_ISSUE]: no('edit issues'),
    [R.DELETE_ISSUE]: no('delete issues'),
    [R.REORDER]: no('reorder claims and issues'),
    [R.PIN_ISSUES]: no('pre-select and pin issues'),
    [R.HIGHLIGHT_RANKING]: no('set highlight ranking'),
    [R.CREATE_GROUP]: no('create Private Analysis Groups'),
    [R.RENAME_GROUP]: no('rename Private Analysis Groups'),
    [R.DELETE_GROUP]: no('delete Private Analysis Groups'),
    [R.PUT_MARKS_IN_GROUP]: no('put marks in a Private Analysis Group'),
});

/** D3 (a): the Fact, QFact and DocLink writes that also need FDW by its switch rule. */
export const READER_FDW_KEYS: ReadonlySet<string> = new Set<string>([
    R.EDIT_QFACT, R.DELETE_QFACT, R.CONVERT_QFACT, R.CHANGE_ISSUES_MANY,
    R.CREATE_FACT, R.EDIT_FACT, R.DELETE_FACT, R.SET_STATUS, R.ADD_FACT_LINKS,
    R.CREATE_DOCLINK, R.DELETE_DOCLINK,
]);

/** D3 (a): the two keys with an old code, checked only by that code's switch rule. */
const OLD_CODE_OF: Readonly<Record<string, 'AM' | 'FDW'>> = Object.freeze({
    [R.DRAW_MARKS]: 'AM',
    [R.CAPTURE_QFACT]: 'FDW',
});

/** The Reader card's rules for the shared check (card-key-check.ts). */
export const READER_RULES: CardKeyRules = Object.freeze({
    denied: READER_DENIED,
    oldCodeOf: OLD_CODE_OF,
    alsoNeeds: (key: string) => (READER_FDW_KEYS.has(key) ? 'FDW' : undefined),
});

export const READER_NOT_CHECKED = CARD_NOT_CHECKED;

export type ReaderRefusal = CardKeyRefusal;

/** The database port the check needs (DbService.rowQuery and executeRef). */
export type ReaderKeyDb = CardKeyDb;

export const readerKeyRefused = (key: string): ReaderRefusal => cardKeyRefused(READER_RULES, key);
export const readerNotChecked = (): ReaderRefusal => cardNotChecked();

/**
 * null when every one of `keys` is allowed for the person in the case; else the refusal of the first key that is not
 * (403 with its key and sentence), or 503 when a check cannot be read. Call it after the person is known (the token
 * user) and before any work; a super admin is let through by the caller.
 */
export function readerKeyRefusal(db: ReaderKeyDb, nCaseid: unknown, nUserid: unknown, keys: readonly string[]): Promise<ReaderRefusal | null> {
    return cardKeyRefusal(db, READER_RULES, nCaseid, nUserid, keys);
}

export { ACTIVE_MEMBER_SQL };

/**
 * readerKeyRefusal for a member of the case. A person with no active team row (a session assignee, whom the routes'
 * session rule lets do their own work) has no catalogue: they keep today's rule (plan: assignees unchanged), so null.
 * 503 when membership cannot be read.
 */
export function readerMemberKeyRefusal(db: ReaderKeyDb, nCaseid: unknown, nUserid: unknown, keys: readonly string[]): Promise<ReaderRefusal | null> {
    return cardMemberKeyRefusal(db, READER_RULES, nCaseid, nUserid, keys);
}
