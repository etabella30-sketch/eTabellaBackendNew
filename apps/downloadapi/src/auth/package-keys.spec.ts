import { BadRequestException } from '@nestjs/common';
import { EXP } from '@app/global/utility/module-permission/exports-keys';
import { packageCreateKeys, packageRerunKeys } from './package-keys';

const inc = (...includes: unknown[]) => JSON.stringify({ includes, sections: ['A'] });

describe('package keys (Exports and outputs card, D4/D5 a)', () => {
    describe('packageCreateKeys: a new package', () => {
        it('a plain package needs Prepare a case package; its includes add their data keys', () => {
            expect(packageCreateKeys({ isHyperlink: false, jInclude: inc('evidence', 'transcripts') })).toEqual([EXP.PREPARE]);
            expect(packageCreateKeys({ jInclude: inc('evidence', 'annotate', 'facts', 'tags', 'doclinks') }))
                .toEqual([EXP.PREPARE, EXP.BURN_MARKS, EXP.FACTS, EXP.TAGS_TASKS]);
        });

        it('a linked bundle (isHyperlink, or the hyperlink route) needs Export a linked bundle instead (D5)', () => {
            expect(packageCreateKeys({ isHyperlink: true, jInclude: inc('evidence') })).toEqual([EXP.LINKED_BUNDLE]);
            expect(packageCreateKeys({ isHyperlink: false }, true)).toEqual([EXP.LINKED_BUNDLE]);
            expect(packageCreateKeys({ isHyperlink: true, jInclude: inc('annotate') })).toEqual([EXP.BURN_MARKS, EXP.LINKED_BUNDLE]);
        });

        it('no includes, an empty string or a JSON value with no includes list: the base key only', () => {
            for (const jInclude of [undefined, null, '', '{}', '[]', '"facts"', '{"includes":"annotate"}', '{"sections":["A"]}']) {
                expect({ jInclude, keys: packageCreateKeys({ jInclude }) }).toEqual({ jInclude, keys: [EXP.PREPARE] });
            }
        });

        it('includes that are not JSON are refused (400), never read as "none"', () => {
            for (const jInclude of ['{includes:[annotate]}', '{"includes":["annotate"]', 'annotate']) {
                expect(() => packageCreateKeys({ jInclude })).toThrow(BadRequestException);
            }
        });

        it('reads the includes the way Postgres jsonb does: the last of two same-named keys wins', () => {
            expect(packageCreateKeys({ jInclude: '{"includes":[],"includes":["annotate"]}' })).toEqual([EXP.PREPARE, EXP.BURN_MARKS]);
        });
    });

    describe('packageRerunKeys: retry / start of a stored package (Regenerate and what a new one would need)', () => {
        it('a stored plain package with includes (jsonb object, or text)', () => {
            expect(packageRerunKeys({ isHyperlink: false, jInclude: { includes: ['evidence', 'annotate', 'facts'] } }))
                .toEqual([EXP.PREPARE, EXP.BURN_MARKS, EXP.FACTS, EXP.REGENERATE]);
            expect(packageRerunKeys({ isHyperlink: false, jInclude: inc('tags') })).toEqual([EXP.PREPARE, EXP.TAGS_TASKS, EXP.REGENERATE]);
        });

        it('a stored linked bundle; a package stored before includes existed (no jInclude column)', () => {
            expect(packageRerunKeys({ isHyperlink: true, jInclude: null })).toEqual([EXP.LINKED_BUNDLE, EXP.REGENERATE]);
            expect(packageRerunKeys({ isHyperlink: null, jInclude: undefined })).toEqual([EXP.PREPARE, EXP.REGENERATE]);
        });

        it('stored includes the builder cannot read either add no key (no throw)', () => {
            expect(packageRerunKeys({ isHyperlink: false, jInclude: 'not json' })).toEqual([EXP.PREPARE, EXP.REGENERATE]);
            expect(packageRerunKeys({ isHyperlink: false, jInclude: ['annotate'] })).toEqual([EXP.PREPARE, EXP.REGENERATE]);
        });
    });
});
