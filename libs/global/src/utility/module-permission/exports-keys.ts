import { ForbiddenException, ServiceUnavailableException } from '@nestjs/common';
import {
    CardKeyDb, CardKeyRefusal, CardKeyRules, cardKeyRefused, cardMemberKeyRefusal, cardNotChecked,
} from './card-key-check';
import type { ModuleScope } from './module-permission';

/**
 * Exports and outputs card (plan docs/superpowers/plans/2026-12-13-exports-and-outputs-card.md in the front-end repo,
 * owner D1-D10 (a)): the 15 keys shown on the role pages, the refusal sentences (the front end's core/auth/exports-card.ts,
 * word for word) and the check the export, downloadapi, download and coreapi routes ask (the shared card-key-check.ts).
 *
 *  - No key has an old code. D3 (a): Export / Download (ED) stays each route's own check where it is checked today
 *    (assertExportAllowed); the key is asked after it, in the same cases (the stored job's or export's case, never
 *    only the body's).
 *  - D4 (a): a package include also needs its data key (keysForIncludes); a data export needs its type's key
 *    (keysForDataExport; full_workspace both data keys).
 *  - D1 (a): Export the timeline and Share output links have no route of their own: screen-only.
 */
export const EXP = Object.freeze({
    OPEN: 'exp.open_outputs',
    PREPARE: 'exp.prepare_case_package',
    BURN_MARKS: 'exp.burn_marks_into_package_pdfs',
    MASTER_INDEX: 'exp.export_master_index',
    FACTS: 'exp.export_facts_qfacts_and_doclinks',
    TAGS_TASKS: 'exp.export_tags_and_tasks',
    TRANSCRIPT_INDEX: 'exp.export_transcript_index',
    MARKED_PDF: 'exp.marked_pdf',
    LINKED_BUNDLE: 'exp.export_linked_bundle',
    TIMELINE: 'exp.export_timeline',
    DOWNLOAD: 'exp.download_output',
    REGENERATE: 'exp.regenerate_output',
    SHARE: 'exp.share_output_link',
    DELETE: 'exp.delete_output',
    DELETE_ALL: 'exp.delete_all_outputs',
} as const);
export type ExpKey = (typeof EXP)[keyof typeof EXP];

const E = EXP;
const no = (what: string) => `You do not have permission to ${what} in this case.`;

/** The refusal sentence of each key; the front end adds who can give access. */
export const EXP_DENIED: Readonly<Record<ExpKey, string>> = Object.freeze({
    [E.OPEN]: no('open Outputs'),
    [E.PREPARE]: no('prepare a case package'),
    [E.BURN_MARKS]: no('burn marks into package PDFs'),
    [E.MASTER_INDEX]: no('export the Master Index'),
    [E.FACTS]: no('export facts, QFacts and DocLinks'),
    [E.TAGS_TASKS]: no('export tags and tasks'),
    [E.TRANSCRIPT_INDEX]: no('export the transcript index'),
    [E.MARKED_PDF]: no('export PDFs with marks'),
    [E.LINKED_BUNDLE]: no('export a linked bundle'),
    [E.TIMELINE]: no('export the timeline'),
    [E.DOWNLOAD]: no('download outputs'),
    [E.REGENERATE]: no('regenerate outputs'),
    [E.SHARE]: no('share output links'),
    [E.DELETE]: no('delete outputs'),
    [E.DELETE_ALL]: no('delete all outputs'),
});

/** The card's rules for the shared check: no old code, and no key needs one (ED is the routes' own check). */
export const EXP_RULES: CardKeyRules = Object.freeze({
    denied: EXP_DENIED,
    oldCodeOf: Object.freeze({}),
    alsoNeeds: () => undefined,
});

export const expKeyRefused = (key: string): CardKeyRefusal => cardKeyRefused(EXP_RULES, key);

/** The key each case-data export type needs (the export app's DATA_EXPORT_TYPES). */
const DATA_EXPORT_KEYS: ReadonlyMap<string, readonly ExpKey[]> = new Map<string, readonly ExpKey[]>([
    ['facts', [E.FACTS]],
    ['qfacts', [E.FACTS]],
    ['doclinks', [E.FACTS]],
    ['tags', [E.TAGS_TASKS]],
    ['tasks', [E.TAGS_TASKS]],
    ['evidence_index', [E.MASTER_INDEX]],
    ['transcript_index', [E.TRANSCRIPT_INDEX]],
    // full_workspace bundles facts, QFacts, DocLinks, tags and tasks (type-source.ts).
    ['full_workspace', [E.FACTS, E.TAGS_TASKS]],
]);

/** The keys a data export of `cType` needs; null for a type that is not one (the caller refuses). */
export function keysForDataExport(cType: unknown): readonly ExpKey[] | null {
    return typeof cType === 'string' ? DATA_EXPORT_KEYS.get(cType) ?? null : null;
}

/**
 * The data key each package include also needs (the package builder's names: package-reports.service.ts REPORT_MAP,
 * annotate-evidence.service.ts). evidence, transcripts and meta need none; a name the builder ignores needs none.
 */
const INCLUDE_KEYS: ReadonlyMap<string, ExpKey> = new Map<string, ExpKey>([
    ['annotate', E.BURN_MARKS],
    ['facts', E.FACTS],
    ['doclinks', E.FACTS],
    ['tags', E.TAGS_TASKS],
]);
const KEY_ORDER: readonly ExpKey[] = Object.values(EXP);

/** The keys a package's includes need, each once, in the card's order; none for anything that is not a list. */
export function keysForIncludes(includes: unknown): ExpKey[] {
    if (!Array.isArray(includes)) return [];
    const wanted = new Set<ExpKey>();
    for (const name of includes) {
        const key = typeof name === 'string' ? INCLUDE_KEYS.get(name) : undefined;
        if (key) wanted.add(key);
    }
    return KEY_ORDER.filter((k) => wanted.has(k));
}

/**
 * null when every one of `keys` is allowed for the caller in at least one case of the scope (the cases through which
 * the route reaches its object, as the ED check reads them); else the refusal of the first case's first key that is off
 * (403), or 503 when a read fails or a non-admin scope names no case (fail closed). A global admin is not asked. A person
 * with no active team row in a case keeps today's rule there (cardMemberKeyRefusal).
 */
export async function expScopeKeyRefusal(db: CardKeyDb, nUserid: unknown, scope: ModuleScope, keys: readonly string[]): Promise<CardKeyRefusal | null> {
    if (scope.bAdmin === true || !keys.length) return null;
    if (!scope.nCaseids.length) return cardNotChecked();
    let first: CardKeyRefusal | null = null;
    for (const nCaseid of scope.nCaseids) {
        const refusal = await cardMemberKeyRefusal(db, EXP_RULES, nCaseid, nUserid, keys);
        if (!refusal) return null;
        if (refusal.status === 503) return refusal;
        first ??= refusal;
    }
    return first;
}

/** expScopeKeyRefusal as a thrown exception with the flat body: ForbiddenException (403) or ServiceUnavailableException (503). */
export async function assertExpKeysInScope(db: CardKeyDb, nUserid: unknown, scope: ModuleScope, keys: readonly string[]): Promise<void> {
    const refusal = await expScopeKeyRefusal(db, nUserid, scope, keys);
    if (!refusal) return;
    throw refusal.status === 503 ? new ServiceUnavailableException(refusal.body) : new ForbiddenException(refusal.body);
}
