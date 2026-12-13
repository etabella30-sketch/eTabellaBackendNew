import { ForbiddenException, HttpException, ServiceUnavailableException } from '@nestjs/common';
import {
    EXP, EXP_DENIED, EXP_RULES, assertExpKeysInScope, expKeyRefused, expScopeKeyRefusal, keysForDataExport, keysForIncludes,
} from './exports-keys';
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
        return { success: false, error: 'unexpected SQL' };
    }),
    executeRef: jest.fn(),
});

describe('Exports and outputs card keys', () => {
    it('the 15 keys shown on the role pages', () => {
        expect(Object.values(EXP)).toEqual([
            'exp.open_outputs', 'exp.prepare_case_package', 'exp.burn_marks_into_package_pdfs', 'exp.export_master_index',
            'exp.export_facts_qfacts_and_doclinks', 'exp.export_tags_and_tasks', 'exp.export_transcript_index',
            'exp.marked_pdf', 'exp.export_linked_bundle', 'exp.export_timeline', 'exp.download_output',
            'exp.regenerate_output', 'exp.share_output_link', 'exp.delete_output', 'exp.delete_all_outputs',
        ]);
    });

    it('a sentence for every key, word for word with the front end (core/auth/exports-card.ts)', () => {
        const no = (what: string) => `You do not have permission to ${what} in this case.`;
        expect(EXP_DENIED).toEqual({
            [EXP.OPEN]: no('open Outputs'),
            [EXP.PREPARE]: no('prepare a case package'),
            [EXP.BURN_MARKS]: no('burn marks into package PDFs'),
            [EXP.MASTER_INDEX]: no('export the Master Index'),
            [EXP.FACTS]: no('export facts, QFacts and DocLinks'),
            [EXP.TAGS_TASKS]: no('export tags and tasks'),
            [EXP.TRANSCRIPT_INDEX]: no('export the transcript index'),
            [EXP.MARKED_PDF]: no('export PDFs with marks'),
            [EXP.LINKED_BUNDLE]: no('export a linked bundle'),
            [EXP.TIMELINE]: no('export the timeline'),
            [EXP.DOWNLOAD]: no('download outputs'),
            [EXP.REGENERATE]: no('regenerate outputs'),
            [EXP.SHARE]: no('share output links'),
            [EXP.DELETE]: no('delete outputs'),
            [EXP.DELETE_ALL]: no('delete all outputs'),
        });
    });

    it('no key has an old code and none needs one (ED stays the routes\' own check, D3 a)', () => {
        expect(EXP_RULES.oldCodeOf).toEqual({});
        for (const key of Object.values(EXP)) expect(EXP_RULES.alsoNeeds(key)).toBeUndefined();
    });

    it('a refusal is the flat 403 with the key and its sentence', () => {
        expect(expKeyRefused(EXP.DELETE)).toEqual({
            status: 403,
            body: { msg: -1, value: EXP_DENIED[EXP.DELETE], message: EXP_DENIED[EXP.DELETE], cCode: 'permission_denied', cKey: EXP.DELETE },
        });
    });

    describe('keysForDataExport: the key a data export type needs', () => {
        it('maps every type the export app accepts', () => {
            expect(keysForDataExport('facts')).toEqual([EXP.FACTS]);
            expect(keysForDataExport('qfacts')).toEqual([EXP.FACTS]);
            expect(keysForDataExport('doclinks')).toEqual([EXP.FACTS]);
            expect(keysForDataExport('tags')).toEqual([EXP.TAGS_TASKS]);
            expect(keysForDataExport('tasks')).toEqual([EXP.TAGS_TASKS]);
            expect(keysForDataExport('evidence_index')).toEqual([EXP.MASTER_INDEX]);
            expect(keysForDataExport('transcript_index')).toEqual([EXP.TRANSCRIPT_INDEX]);
        });

        it('full_workspace needs both data keys it bundles (facts, QFacts, DocLinks; tags and tasks)', () => {
            expect(keysForDataExport('full_workspace')).toEqual([EXP.FACTS, EXP.TAGS_TASKS]);
        });

        it('an unknown, odd-cased or missing type is null (the caller refuses; nothing is let through)', () => {
            for (const t of ['FACTS', 'facts ', 'everything', '', null, undefined, 7, ['facts'], { cType: 'facts' }, '__proto__', 'constructor']) {
                expect({ t, keys: keysForDataExport(t) }).toEqual({ t, keys: null });
            }
        });
    });

    describe('keysForIncludes: the data keys a package include also needs (D4 a)', () => {
        it('facts and doclinks need the facts key, tags the tags key, annotate burn marks', () => {
            expect(keysForIncludes(['evidence', 'facts'])).toEqual([EXP.FACTS]);
            expect(keysForIncludes(['evidence', 'doclinks'])).toEqual([EXP.FACTS]);
            expect(keysForIncludes(['tags'])).toEqual([EXP.TAGS_TASKS]);
            expect(keysForIncludes(['annotate'])).toEqual([EXP.BURN_MARKS]);
        });

        it('each key once, in the card order, whatever the include order', () => {
            expect(keysForIncludes(['annotate', 'tags', 'doclinks', 'facts', 'evidence', 'transcripts', 'meta']))
                .toEqual([EXP.BURN_MARKS, EXP.FACTS, EXP.TAGS_TASKS]);
        });

        it('evidence, transcripts, meta and names the package builder ignores need no key; a non-list needs none', () => {
            expect(keysForIncludes(['evidence', 'transcripts', 'meta', 'FACTS', 'other', 3, null])).toEqual([]);
            for (const v of [undefined, null, 'facts', { includes: ['facts'] }, 5]) expect(keysForIncludes(v)).toEqual([]);
        });
    });

    describe('expScopeKeyRefusal / assertExpKeysInScope: the keys in the cases the route reaches', () => {
        it('a global admin is never asked', async () => {
            const db = fakeDb([]);
            expect(await expScopeKeyRefusal(db as any, USER, { bAdmin: true, nCaseids: [] }, [EXP.DELETE])).toBeNull();
            expect(db.rowQuery).not.toHaveBeenCalled();
        });

        it('allowed when every key is on in the case; refused naming the first key that is off', async () => {
            const db = fakeDb([`${CASE_A}|${EXP.FACTS}`]);
            expect(await expScopeKeyRefusal(db as any, USER, { bAdmin: false, nCaseids: [CASE_A] }, [EXP.FACTS])).toBeNull();
            expect(await expScopeKeyRefusal(db as any, USER, { bAdmin: false, nCaseids: [CASE_A] }, [EXP.FACTS, EXP.TAGS_TASKS]))
                .toEqual(expKeyRefused(EXP.TAGS_TASKS));
        });

        it('a file reached through two cases: allowed when one case allows every key, refused when none does', async () => {
            const scope = { bAdmin: false, nCaseids: [CASE_A, CASE_B] };
            expect(await expScopeKeyRefusal(fakeDb([`${CASE_B}|${EXP.DOWNLOAD}`]) as any, USER, scope, [EXP.DOWNLOAD])).toBeNull();
            expect(await expScopeKeyRefusal(fakeDb([]) as any, USER, scope, [EXP.DOWNLOAD])).toEqual(expKeyRefused(EXP.DOWNLOAD));
        });

        it('a person with no active team row in the case keeps today\'s rule (not asked)', async () => {
            const db = fakeDb([], []);
            expect(await expScopeKeyRefusal(db as any, USER, { bAdmin: false, nCaseids: [CASE_A] }, [EXP.DELETE])).toBeNull();
        });

        it('fails closed: no case for a non-admin, or a read that fails, is 503', async () => {
            expect((await expScopeKeyRefusal(fakeDb([]) as any, USER, { bAdmin: false, nCaseids: [] }, [EXP.OPEN]))?.status).toBe(503);
            expect((await expScopeKeyRefusal(fakeDb([], [CASE_A], true) as any, USER, { bAdmin: false, nCaseids: [CASE_A] }, [EXP.OPEN]))?.status).toBe(503);
        });

        it('no key asked: allowed without a read', async () => {
            const db = fakeDb([]);
            expect(await expScopeKeyRefusal(db as any, USER, { bAdmin: false, nCaseids: [CASE_A] }, [])).toBeNull();
            expect(db.rowQuery).not.toHaveBeenCalled();
        });

        it('assertExpKeysInScope throws the refusal as an HttpException with the flat body (403 or 503)', async () => {
            await expect(assertExpKeysInScope(fakeDb([`${CASE_A}|${EXP.OPEN}`]) as any, USER, { bAdmin: false, nCaseids: [CASE_A] }, [EXP.OPEN]))
                .resolves.toBeUndefined();
            const refused = await assertExpKeysInScope(fakeDb([]) as any, USER, { bAdmin: false, nCaseids: [CASE_A] }, [EXP.OPEN]).catch((e) => e);
            expect(refused).toBeInstanceOf(ForbiddenException);
            expect((refused as HttpException).getResponse()).toEqual(expKeyRefused(EXP.OPEN).body);
            const down = await assertExpKeysInScope(fakeDb([], [CASE_A], true) as any, USER, { bAdmin: false, nCaseids: [CASE_A] }, [EXP.OPEN]).catch((e) => e);
            expect(down).toBeInstanceOf(ServiceUnavailableException);
            expect((down as HttpException).getResponse()).toMatchObject({ msg: -1, value: 'Try again' });
        });
    });
});
