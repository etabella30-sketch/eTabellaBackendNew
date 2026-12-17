import { todayInZone, toImportRows } from './case-members-import';

/*
 * Case Users Import (owner 2026-12-10): the browser sends "Access until" as the day typed; coreapi turns it into the
 * stored access end (the start of the next day in the case time zone, as Task 27 R4 does for one person), or marks the
 * row x 'invalid_date' when the day cannot be read or has passed. et_case_members_bulk_add gives such a row the status
 * invalid_date.
 */
describe('toImportRows', () => {
    const ZONE = 'Asia/Kolkata';
    const TODAY = '2026-12-10';
    const row = (d: string) => ({ n: 2, e: 'a@example.test', t: 'Claimant', r: '', d });
    const one = (d: string) => toImportRows([row(d)], ZONE, TODAY)[0];

    it('a yyyy-mm-dd day is stored as the start of the next day in the case zone', () => {
        expect(one('2026-12-31')).toEqual({ n: 2, e: 'a@example.test', t: 'Claimant', r: '', a: '2026-12-31T18:30:00.000Z', x: null });
    });

    it('a dd/mm/yyyy day is read the same way', () => {
        expect(one('31/12/2026').a).toBe('2026-12-31T18:30:00.000Z');
    });

    it('spaces around the day are ignored', () => {
        expect(one('  2026-12-31 ').a).toBe('2026-12-31T18:30:00.000Z');
    });

    it('no day: no access end', () => {
        expect(one('')).toEqual({ n: 2, e: 'a@example.test', t: 'Claimant', r: '', a: null, x: null });
        expect(one('   ')).toMatchObject({ a: null, x: null });
    });

    it('a day that does not exist is invalid', () => {
        expect(one('2026-02-30')).toMatchObject({ a: null, x: 'invalid_date' });
        expect(one('30/02/2026')).toMatchObject({ a: null, x: 'invalid_date' });
    });

    it('text that is not a day is invalid', () => {
        expect(one('next week')).toMatchObject({ a: null, x: 'invalid_date' });
        expect(one('12/31/2026')).toMatchObject({ a: null, x: 'invalid_date' });
    });

    it('yesterday is invalid, today is accepted (access through the end of today)', () => {
        expect(one('2026-12-09')).toMatchObject({ a: null, x: 'invalid_date' });
        expect(one('2026-12-10')).toMatchObject({ a: '2026-12-10T18:30:00.000Z', x: null });
    });

    it('keeps the order and passes n, e, t and r as sent', () => {
        const out = toImportRows([{ n: 7, e: ' X@Y.Z ', t: ' team ', r: 'Presenter', d: '' }, row('')], ZONE, TODAY);
        expect(out.map((r) => r.n)).toEqual([7, 2]);
        expect(out[0]).toEqual({ n: 7, e: ' X@Y.Z ', t: ' team ', r: 'Presenter', a: null, x: null });
    });
});

describe('todayInZone', () => {
    it('is the calendar day in that zone', () => {
        expect(todayInZone('Asia/Kolkata', new Date('2026-12-10T19:00:00Z'))).toBe('2026-12-11');
        expect(todayInZone('America/New_York', new Date('2026-12-10T03:00:00Z'))).toBe('2026-12-09');
        expect(todayInZone('UTC', new Date('2026-12-10T00:00:00Z'))).toBe('2026-12-10');
    });
});
