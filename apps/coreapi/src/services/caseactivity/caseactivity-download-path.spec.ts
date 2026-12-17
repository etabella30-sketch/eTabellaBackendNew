import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import { parseCaseActivityDownload, resolveInsideAssets } from './caseactivity-download-path';

const CASE = '3f2504e0-4f89-41d3-9a0c-0305e82c3301';
const CASE_UP = CASE.toUpperCase();
const FILE = 'Pagination_1733300000000.xlsx';

describe('parseCaseActivityDownload: the only download GET caseactivity/download serves', () => {
  it('accepts the export downlaodscan_paginate writes, and rebuilds the path from its parts', () => {
    expect(parseCaseActivityDownload(`doc/case${CASE}/${FILE}`)).toEqual({
      nCaseid: CASE,
      fileName: FILE,
      relPath: `doc/case${CASE}/${FILE}`,
    });
  });

  it('accepts an upper-case case id, answers the id in lower case and keeps the folder name as written', () => {
    expect(parseCaseActivityDownload(`doc/case${CASE_UP}/${FILE}`)).toEqual({
      nCaseid: CASE,
      fileName: FILE,
      relPath: `doc/case${CASE_UP}/${FILE}`,
    });
  });

  it('accepts 1 to 17 digits of epoch milliseconds, and no more', () => {
    expect(parseCaseActivityDownload(`doc/case${CASE}/Pagination_1.xlsx`)?.fileName).toBe('Pagination_1.xlsx');
    expect(parseCaseActivityDownload(`doc/case${CASE}/Pagination_${'9'.repeat(17)}.xlsx`)?.fileName).toBe(`Pagination_${'9'.repeat(17)}.xlsx`);
    expect(parseCaseActivityDownload(`doc/case${CASE}/Pagination_${'9'.repeat(18)}.xlsx`)).toBeNull();
  });

  it.each([
    ['a path out of the assets folder', '../../etc/passwd'],
    ['.. inside the case folder', `doc/case${CASE}/../../x.xlsx`],
    ['.. after the file name', `doc/case${CASE}/Pagination_1.xlsx/../../../x`],
    ['a . segment', `doc/case${CASE}/./Pagination_1.xlsx`],
    ['a leading ./', `./doc/case${CASE}/Pagination_1.xlsx`],
    ['backslashes', `doc\\case${CASE}\\Pagination_1.xlsx`],
    ['a leading slash', `/doc/case${CASE}/Pagination_1.xlsx`],
    ['a drive letter', 'C:/x'],
    ['a drive letter before the export', `C:/doc/case${CASE}/Pagination_1.xlsx`],
    ['a UNC path', `\\\\server\\share\\doc\\case${CASE}\\Pagination_1.xlsx`],
    ['an encoded NUL', `doc/case${CASE}/Pagination_1.xlsx%00.png`],
    ['encoded dots', `doc/case${CASE}/%2e%2e/x.xlsx`],
    ['encoded upper-case dots', `doc/case${CASE}/%2E%2E/x.xlsx`],
    ['an encoded slash', `doc%2fcase${CASE}%2fPagination_1.xlsx`],
    ['an encoded upper-case slash', `doc%2Fcase${CASE}%2FPagination_1.xlsx`],
    ['an encoded backslash', `doc%5ccase${CASE}%5cPagination_1.xlsx`],
    ['an encoded upper-case backslash', `doc%5Ccase${CASE}%5CPagination_1.xlsx`],
    ['a raw NUL', `doc/case${CASE}/Pagination_1.xlsx\u0000.png`],
    ['a control character', `doc/case${CASE}/Pagination_1\u0007.xlsx`],
    ['a trailing newline', `doc/case${CASE}/Pagination_1.xlsx\n`],
    ['a case that is not a uuid', 'doc/case12345/Pagination_1.xlsx'],
    ['a uuid without hyphens', `doc/case${CASE.replace(/-/g, '')}/Pagination_1.xlsx`],
    ['a uuid with a non-hex letter', `doc/case${CASE.replace('f', 'g')}/Pagination_1.xlsx`],
    ['a uuid in braces', `doc/case{${CASE}}/Pagination_1.xlsx`],
    ['another file name', `doc/case${CASE}/Other_1.xlsx`],
    ['another extension', `doc/case${CASE}/Pagination_1.xls`],
    ['an upper-case extension', `doc/case${CASE}/Pagination_1.XLSX`],
    ['no digits', `doc/case${CASE}/Pagination_.xlsx`],
    ['letters for digits', `doc/case${CASE}/Pagination_12a.xlsx`],
    ['an extra segment', `doc/case${CASE}/sub/Pagination_1.xlsx`],
    ['an extra leading segment', `x/doc/case${CASE}/Pagination_1.xlsx`],
    ['a doubled slash', `doc//case${CASE}/Pagination_1.xlsx`],
    ['another top folder', `Doc/case${CASE}/Pagination_1.xlsx`],
    ['a trailing space', `doc/case${CASE}/Pagination_1.xlsx `],
    ['a leading space', ` doc/case${CASE}/Pagination_1.xlsx`],
    ['a 201-character string', 'a'.repeat(201)],
    ['a 201-character string that starts like an export', `doc/case${CASE}/Pagination_1.xlsx`.padEnd(201, 'x')],
    ['an empty string', ''],
  ])('refuses %s', (_label, cPath) => {
    expect(parseCaseActivityDownload(cPath)).toBeNull();
  });

  it.each([
    ['undefined', undefined],
    ['null', null],
    ['a number', 123],
    ['an array', [`doc/case${CASE}/${FILE}`]],
    ['an object', { toString: () => `doc/case${CASE}/${FILE}` }],
  ])('refuses %s', (_label, cPath) => {
    expect(parseCaseActivityDownload(cPath)).toBeNull();
  });
});

describe('resolveInsideAssets: containment under ASSETS (defence in depth)', () => {
  let tmpRoot: string;
  let assets: string;

  beforeAll(() => {
    tmpRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'caseactivity-path-'));
    assets = path.join(tmpRoot, 'assets');
    fs.mkdirSync(assets);
  });
  afterAll(() => {
    fs.rmSync(tmpRoot, { recursive: true, force: true });
  });

  it('answers the absolute path of a file under ASSETS, with or without a trailing separator on ASSETS', () => {
    const want = path.join(assets, 'doc', `case${CASE}`, FILE);
    expect(resolveInsideAssets(assets, `doc/case${CASE}/${FILE}`)).toBe(want);
    expect(resolveInsideAssets(assets + path.sep, `doc/case${CASE}/${FILE}`)).toBe(want);
  });

  it.each([
    ['a parent of ASSETS', '../secret.txt'],
    ['ASSETS itself', '.'],
    ['an empty path (ASSETS itself)', ''],
    ['a sibling folder whose name starts with the ASSETS name', '../assets-other/x.xlsx'],
    ['a deep climb out', `doc/case${CASE}/../../../x`],
  ])('refuses %s', (_label, relPath) => {
    expect(resolveInsideAssets(assets, relPath)).toBeNull();
  });

  it('refuses an absolute path elsewhere', () => {
    expect(resolveInsideAssets(assets, path.join(tmpRoot, 'secret.txt'))).toBeNull();
  });

  it.each([
    ['undefined', undefined],
    ['an empty string', ''],
    ['a number', 1],
  ])('refuses when ASSETS is %s', (_label, root) => {
    expect(resolveInsideAssets(root, `doc/case${CASE}/${FILE}`)).toBeNull();
  });
});
