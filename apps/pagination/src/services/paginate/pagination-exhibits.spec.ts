import { EXHIBIT_SQL, attachExhibits, cleanExhibit, needsExhibit } from './pagination-exhibits';

/**
 * Pagination dialog "What should appear on each page?" (owner prototype 2026-12-15): "Exhibit number only" and
 * "Tab reference and exhibit number" need each file's exhibit number (BundleDetail.cExhibitno) on the stamper's job.
 */
const ID1 = '0b0f3c3e-1111-4a4a-9a9a-000000000001';
const ID2 = '0b0f3c3e-1111-4a4a-9a9a-000000000002';
const ID3 = '0b0f3c3e-1111-4a4a-9a9a-000000000003';

describe('needsExhibit', () => {
  it('is true only for the exhibit and both labels', () => {
    expect(needsExhibit({ label: 'exhibit' })).toBe(true);
    expect(needsExhibit({ label: 'both' })).toBe(true);
    expect(needsExhibit({ label: 'tab' })).toBe(false);
    expect(needsExhibit({ fs: '16' })).toBe(false); // older settings: tab reference only
    expect(needsExhibit(undefined)).toBe(false);
    expect(needsExhibit(null)).toBe(false);
    expect(needsExhibit({ label: 'EXHIBIT' })).toBe(false);
  });

  it('reads settings that arrive as JSON text too', () => {
    expect(needsExhibit('{"label":"both"}')).toBe(true);
    expect(needsExhibit('{"label":"tab"}')).toBe(false);
    expect(needsExhibit('not json')).toBe(false);
  });
});

describe('cleanExhibit', () => {
  it('keeps the number on one line with single spaces', () => {
    expect(cleanExhibit('  R-176,\n 177 ')).toBe('R-176, 177');
    expect(cleanExhibit('C-12\t\tA')).toBe('C-12 A');
  });

  it('drops control characters and is empty for nothing', () => {
    expect(cleanExhibit('C\u0000-1\u001f2')).toBe('C-12');
    expect(cleanExhibit(null)).toBe('');
    expect(cleanExhibit(undefined)).toBe('');
    expect(cleanExhibit('   ')).toBe('');
  });

  it('caps a runaway value at 200 characters', () => {
    expect(cleanExhibit('X'.repeat(500))).toHaveLength(200);
  });
});

describe('attachExhibits', () => {
  const job = (nID: string, label?: string) => ({ nID, cTab: 'A1', jPagination: label ? { label } : { fs: '16' } });

  it('asks the database nothing when no file shows an exhibit number', async () => {
    const db = { rowQuery: jest.fn() };
    const jobs = [job(ID1), job(ID2, 'tab')];
    await expect(attachExhibits(db as any, jobs)).resolves.toBe(true);
    expect(db.rowQuery).not.toHaveBeenCalled();
    expect(jobs[0]).not.toHaveProperty('cExhibit');
  });

  it('reads every needed exhibit number in one parameterised query and puts it on each job', async () => {
    const db = { rowQuery: jest.fn().mockResolvedValue({ success: true, data: [{ nID: ID1, cExhibitno: ' C-12 ' }, { nID: ID2, cExhibitno: null }] }) };
    const jobs = [job(ID1, 'both'), job(ID2, 'exhibit'), job(ID3, 'tab'), job(ID1, 'both')];
    await expect(attachExhibits(db as any, jobs)).resolves.toBe(true);
    expect(db.rowQuery).toHaveBeenCalledTimes(1);
    expect(db.rowQuery).toHaveBeenCalledWith(EXHIBIT_SQL, [[ID1, ID2]]);
    expect(jobs.map(j => (j as any).cExhibit)).toEqual(['C-12', '', undefined, 'C-12']);
  });

  it('gives a file the database does not return an empty exhibit number (the stamper uses the tab reference)', async () => {
    const db = { rowQuery: jest.fn().mockResolvedValue({ success: true, data: [] }) };
    const jobs = [job(ID1, 'both')];
    await attachExhibits(db as any, jobs);
    expect((jobs[0] as any).cExhibit).toBe('');
  });

  it('never sends an id that is not a uuid', async () => {
    const db = { rowQuery: jest.fn().mockResolvedValue({ success: true, data: [] }) };
    const jobs = [job("x'); drop table x;--", 'both'), job(ID2, 'both')];
    await attachExhibits(db as any, jobs);
    expect(db.rowQuery).toHaveBeenCalledWith(EXHIBIT_SQL, [[ID2]]);
    expect((jobs[0] as any).cExhibit).toBe('');
  });

  it('marks the files that needed a number when the database cannot be read, and says so', async () => {
    const db = { rowQuery: jest.fn().mockResolvedValue({ success: false, error: 'boom' }) };
    const jobs = [job(ID1, 'both'), job(ID2, 'tab')];
    await expect(attachExhibits(db as any, jobs)).resolves.toBe(false);
    expect((jobs[0] as any).bExhibitFailed).toBe(true);
    expect((jobs[0] as any).cExhibit).toBeUndefined();
    expect(jobs[1]).not.toHaveProperty('bExhibitFailed');
  });

  it('treats a thrown database error the same way', async () => {
    const db = { rowQuery: jest.fn().mockRejectedValue(new Error('down')) };
    const jobs = [job(ID1, 'exhibit')];
    await expect(attachExhibits(db as any, jobs)).resolves.toBe(false);
    expect((jobs[0] as any).bExhibitFailed).toBe(true);
  });

  it('copes with no jobs at all', async () => {
    const db = { rowQuery: jest.fn() };
    await expect(attachExhibits(db as any, undefined as any)).resolves.toBe(true);
    await expect(attachExhibits(db as any, [])).resolves.toBe(true);
    expect(db.rowQuery).not.toHaveBeenCalled();
  });
});
