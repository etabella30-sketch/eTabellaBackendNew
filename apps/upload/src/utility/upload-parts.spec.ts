/**
 * Upload redesign Phase 1, item 4: the parts of an upload are the files on disk, and a file is joined only when every
 * part is there and they add up to the size the upload announced.
 */
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';

import { checkParts, listHeldParts } from './upload-parts';

describe('listHeldParts: the parts on disk', () => {
  let dir: string;
  beforeEach(() => { dir = fs.mkdtempSync(path.join(os.tmpdir(), 'upload-parts-')); });
  afterEach(() => fs.rmSync(dir, { recursive: true, force: true }));

  it('lists every whole part with its size', async () => {
    fs.writeFileSync(path.join(dir, '0'), 'aaaa');
    fs.writeFileSync(path.join(dir, '1'), 'bbbb');
    fs.writeFileSync(path.join(dir, '2'), 'cc');
    expect(await listHeldParts(dir)).toEqual(new Map([[0, 4], [1, 4], [2, 2]]));
  });

  it('leaves out parts still arriving, and anything that is not a part', async () => {
    fs.writeFileSync(path.join(dir, '0'), 'aaaa');
    fs.writeFileSync(path.join(dir, '1.7c1e.part'), 'bb'); // on its way, or cut off
    fs.writeFileSync(path.join(dir, 'notes'), 'x');
    fs.writeFileSync(path.join(dir, '01'), 'x'); // not how a part is named
    fs.mkdirSync(path.join(dir, '3'));
    expect(await listHeldParts(dir)).toEqual(new Map([[0, 4]]));
  });

  it('is empty when the upload has no folder (yet, or any more)', async () => {
    expect(await listHeldParts(path.join(dir, 'nothing-here'))).toEqual(new Map());
  });
});

describe('checkParts: may the file be joined?', () => {
  const held = (...sizes: number[]) => new Map(sizes.map((s, n) => [n, s] as [number, number]));

  it('yes, when every part is there and they add up to the size', () => {
    expect(checkParts(held(4, 4, 2), 3, 10)).toEqual({ ok: true, total: 3, bytes: 10, missing: [], message: '' });
  });

  it('no, when a part is missing: it says which', () => {
    const parts = new Map([[0, 4], [2, 2]]);
    const check = checkParts(parts, 4, 10);
    expect(check.ok).toBe(false);
    expect(check.missing).toEqual([1, 3]);
    expect(check.message).toMatch(/missing 2 of 4 parts/);
  });

  it('no, when the parts do not add up to the size the upload announced', () => {
    const check = checkParts(held(4, 3, 2), 3, 10);
    expect(check.ok).toBe(false);
    expect(check.missing).toEqual([]);
    expect(check.message).toMatch(/9 bytes, not 10/);
  });

  it('accepts the size as text, as a form sends it', () => {
    expect(checkParts(held(4, 4, 2), '3', '10').ok).toBe(true);
  });

  it('without an announced size, checks the parts only', () => {
    expect(checkParts(held(4, 4, 2), 3, undefined)).toEqual(expect.objectContaining({ ok: true, bytes: 10 }));
  });

  it('without an announced number of parts, wants every part up to the last one held, with no gap', () => {
    expect(checkParts(held(4, 4, 2), undefined, 10)).toEqual(expect.objectContaining({ ok: true, total: 3 }));
    const gap = checkParts(new Map([[0, 4], [2, 2]]), undefined, undefined);
    expect(gap.ok).toBe(false);
    expect(gap.missing).toEqual([1]);
  });

  it('no, when nothing is held', () => {
    expect(checkParts(new Map(), 2, 10)).toEqual(expect.objectContaining({ ok: false, missing: [0, 1] }));
    expect(checkParts(new Map(), undefined, undefined).ok).toBe(false);
  });

  it('refuses a number of parts that is not a whole number of at least one, or absurdly large', () => {
    for (const bad of [0, -1, 2.5, 'x', 10_000_001]) expect(checkParts(held(4), bad, 4).ok).toBe(false);
  });

  it('ignores parts beyond the announced number (it does not join them)', () => {
    expect(checkParts(held(4, 4, 2, 9), 3, 10)).toEqual(expect.objectContaining({ ok: true, total: 3, bytes: 10 }));
  });

  it('names at most the first 50 missing parts', () => {
    expect(checkParts(new Map(), 500, undefined).missing).toHaveLength(50);
  });
});
