import { plainToInstance } from 'class-transformer';
import { validate } from 'class-validator';

import { PaginationdataController } from '../../controllers/paginationdata/paginationdata.controller';
import { paginationSectionReq } from '../../interfaces/pagination/pagination.interface';
import { PaginationdataService } from './paginationdata.service';

/**
 * POST paginationdata/paginationSection (Admin > Case > Documents, "Pagination" > "Whole section", 2026-12-07):
 * every PDF of a section, with the settings of the Pagination dialog. DB function et_pagination_section_filedata.
 */
const CASE = '6c3da821-9d87-4d9b-95c3-1c6e870d07fb';
const SECTION = '1e9becd0-c419-4fba-a0b6-cd0b438c8cbd';
const USER = '7c987b4c-8228-4254-b6ed-d265be6ffa23';
const STYLE = { fs: '24', ft: 'tibo', fc: '#112233', bc: '#ffffff00', cb: '#ffffff00', position: 'TR', isHide: false };
const BODY = { nCaseid: CASE, nSectionid: SECTION, jPagination: STYLE, bOwnpages: false, nStart: 10, bIncludenumbered: true, nMasterid: USER };

async function errorsOf(plain: Record<string, unknown>): Promise<string[]> {
  const dto = plainToInstance(paginationSectionReq, plain);
  const errors = await validate(dto, { whitelist: true, forbidNonWhitelisted: true });
  const flat = (list: typeof errors, prefix = ''): string[] => list.flatMap(e => [
    ...Object.keys(e.constraints ?? {}).map(k => `${prefix}${e.property}:${k}`),
    ...flat(e.children ?? [], `${prefix}${e.property}.`),
  ]);
  return flat(errors);
}

describe('POST paginationdata/paginationSection — request', () => {
  it('accepts a section with the dialog settings (and the user id the JWT middleware adds)', async () => {
    expect(await errorsOf(BODY)).toEqual([]);
    expect(await errorsOf({ nCaseid: CASE, nSectionid: SECTION, jPagination: STYLE, bOwnpages: true, bIncludenumbered: false })).toEqual([]);
  });

  it('needs the case and the section', async () => {
    expect((await errorsOf({ ...BODY, nCaseid: undefined })).some(e => e.startsWith('nCaseid'))).toBe(true);
    expect((await errorsOf({ ...BODY, nSectionid: undefined })).some(e => e.startsWith('nSectionid'))).toBe(true);
    expect((await errorsOf({ ...BODY, nSectionid: 'x' })).some(e => e.startsWith('nSectionid'))).toBe(true);
  });

  it('refuses a first number that is not a whole number from 1 to 1000000', async () => {
    for (const nStart of [0, -1, 1.5, 1000001, '10']) {
      expect((await errorsOf({ ...BODY, nStart })).some(e => e.startsWith('nStart'))).toBe(true);
    }
  });

  it('refuses a style it does not know: a corner, a colour, a size or a font that is not one, or another field', async () => {
    for (const bad of [{ position: 'XX' }, { fc: 'red; x' }, { bc: '#12' }, { fs: '9999' }, { fs: 'big' }, { ft: '../x' }, { evil: 1 }]) {
      const errors = await errorsOf({ ...BODY, jPagination: { ...STYLE, ...bad } });
      expect(errors.some(e => e.startsWith('jPagination'))).toBe(true);
    }
    expect((await errorsOf({ ...BODY, jPagination: 'x' })).some(e => e.startsWith('jPagination'))).toBe(true);
  });

  it('refuses any other field', async () => {
    expect((await errorsOf({ ...BODY, nBundleid: SECTION })).length).toBeGreaterThan(0);
  });

  const LABEL = { label: 'both', layout: 'separate', exPosition: 'TR', exFs: '14', exPage: false, wrap: true, shrink: true, minFs: '10' };

  it('accepts the label settings of the redesigned dialog (2026-12-15), and a style without them (tab reference only)', async () => {
    expect(await errorsOf({ ...BODY, jPagination: { ...STYLE, ...LABEL } })).toEqual([]);
    expect(await errorsOf({ ...BODY, jPagination: { ...STYLE, ...LABEL, label: 'exhibit', layout: 'stack', exPosition: 'BL', exFs: '72', minFs: '6' } })).toEqual([]);
    expect(await errorsOf({ ...BODY, jPagination: { ...STYLE, label: 'tab' } })).toEqual([]);
  });

  it('refuses a label setting that is not one of the dialog\'s', async () => {
    for (const bad of [{ label: 'all' }, { layout: 'grid' }, { exPosition: 'MID' }, { exFs: '5' }, { exFs: '73' }, { exFs: 'big' },
      { minFs: '0' }, { minFs: '100' }, { exPage: 'yes' }, { wrap: 1 }, { shrink: 'true' }]) {
      const errors = await errorsOf({ ...BODY, jPagination: { ...STYLE, ...LABEL, ...bad } });
      expect(errors.some(e => e.startsWith('jPagination'))).toBe(true);
    }
  });
});

describe('PaginationdataService.getSectionData', () => {
  const run = { msg: 1, jsonData: [{ nID: 'd1', cTab: 'A1', cRefpage: '10-12' }], nCaseid: CASE, nPtaskid: 't1', jUsers: [USER], nLogid: 'l1' };
  let db: { executeRef: jest.Mock };
  let queue: { add: jest.Mock; on: jest.Mock };
  let service: PaginationdataService;

  beforeEach(() => {
    db = { executeRef: jest.fn().mockResolvedValue({ success: true, data: [[run]] }) };
    queue = { add: jest.fn().mockResolvedValue({}), on: jest.fn() };
    const log = { info: jest.fn(), error: jest.fn() };
    service = new PaginationdataService(db as never, {} as never, {} as never, log as never, queue as never, {} as never);
  });

  it('asks the database for the run with the request as it is, and queues it for the stamper', async () => {
    await expect(service.getSectionData(BODY as never)).resolves.toEqual({ msg: 1, value: 'File Pagination in process' });
    expect(db.executeRef).toHaveBeenCalledWith('pagination_section_filedata', BODY);
    expect(queue.add).toHaveBeenCalledWith('PAGINATION',
      { res: { jsonData: run.jsonData, nCaseid: CASE, nPtaskid: 't1', jUsers: [USER], nLogid: 'l1' }, body: BODY },
      expect.objectContaining({ attempts: 3 }));
  });

  it('passes the reason of a refusal on, and queues nothing', async () => {
    db.executeRef.mockResolvedValue({ success: true, data: [[{ msg: -1, value: 'Pagination already in queue' }]] });
    await expect(service.getSectionData(BODY as never)).resolves.toMatchObject({ msg: -1, value: 'Pagination already in queue' });
    expect(queue.add).not.toHaveBeenCalled();
  });

  it('reports a database failure, or a queue that cannot be reached, as msg -1', async () => {
    db.executeRef.mockResolvedValueOnce({ success: false, error: 'boom' });
    await expect(service.getSectionData(BODY as never)).resolves.toMatchObject({ msg: -1 });
    queue.add.mockRejectedValueOnce(new Error('redis down'));
    await expect(service.getSectionData(BODY as never)).resolves.toMatchObject({ msg: -1 });
  });
});

describe('PaginationdataController paginationSection', () => {
  it('hands the body to the service', async () => {
    const service = { getSectionData: jest.fn().mockResolvedValue({ msg: 1 }) };
    const controller = new PaginationdataController(service as never, {} as never, {} as never, {} as never, {} as never);
    await expect(controller.paginateSection(BODY as never)).resolves.toEqual({ msg: 1 });
    expect(service.getSectionData).toHaveBeenCalledWith(BODY);
  });
});
