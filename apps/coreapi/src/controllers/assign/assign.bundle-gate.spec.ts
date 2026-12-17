import { BadRequestException, ForbiddenException, InternalServerErrorException } from '@nestjs/common';
import { AssignController } from './assign.controller';
import { ASSIGN_BUNDLE_ACCESS_SQL, customBundleFileIds } from '../../services/assign/assign-bundle-gate';

/**
 * Security findings V2 and V18 (permission audit 2026-12-08): assign/bundlesassignment, custombundlesassignment and
 * bundlesunassignment ran procedures that act on ids alone. Any signed-in account could copy another case's documents
 * into its own section (and read their storage paths), and any case member could delete folders of any section.
 */
describe('assign bundle routes are checked before their procedure runs (V2 / V18)', () => {
  const ME = '11111111-1111-4111-8111-111111111111';
  const OTHER = '22222222-2222-4222-8222-222222222222';
  const SECTION = '33333333-3333-4333-8333-333333333333';
  const FOLDER = '44444444-4444-4444-8444-444444444444';
  const DOC_A = '55555555-5555-4555-8555-555555555555';
  const DOC_B = '66666666-6666-4666-8666-666666666666';

  const okRow = { cFoldertype: 'CB', nOwnerid: ME, bAdmin: false, bMember: true, bCaseAdmin: false, bFolderOk: true, nDocs: 2, nFolders: 1 };
  const body = () => ({ nMasterid: ME, nSectionid: SECTION, nBundleid: FOLDER, jFiles: `{${DOC_A},${DOC_B}}`, jFolders: `{${FOLDER}}` });

  function make(row: Record<string, unknown> | null | 'fail' | 'throw' = okRow) {
    const db = {
      rowQuery: jest.fn().mockImplementation(async () => {
        if (row === 'throw') throw new Error('down');
        if (row === 'fail') return { success: false, error: 'x' };
        return { success: true, data: row ? [row] : [] };
      }),
    };
    const service = {
      bundlesAssignment: jest.fn().mockResolvedValue({ msg: 1, value: 'Assigned' }),
      custombundlesAssignment: jest.fn().mockResolvedValue({ msg: 1, value: 'Assigned' }),
      bundlesUnAssignment: jest.fn().mockResolvedValue({ msg: 1, value: 'Unassigned' }),
    };
    const controller = new AssignController(service as never, db as never, {} as never);
    return { controller, db, service };
  }

  const routes = [
    ['bundlesAssignment', 'bundlesAssignment'],
    ['bundlesUnAssignment', 'bundlesUnAssignment'],
  ] as const;

  describe.each(routes)('%s', (route, serviceFn) => {
    const run = (ctx: ReturnType<typeof make>, b: Record<string, unknown> = body()) => (ctx.controller[route] as (b: never) => Promise<unknown>).call(ctx.controller, b as never);

    it('passes a request for the caller\'s own custom bundle on, after one look-up with the token user and every id', async () => {
      const ctx = make();
      await expect(run(ctx)).resolves.toMatchObject({ msg: 1 });
      expect(ctx.db.rowQuery).toHaveBeenCalledTimes(1);
      const [sql, params] = ctx.db.rowQuery.mock.calls[0];
      expect(sql).toBe(ASSIGN_BUNDLE_ACCESS_SQL);
      expect(params.slice(0, 5)).toEqual([ME, SECTION, FOLDER, [DOC_A, DOC_B], [FOLDER]]);
      expect(ctx.service[serviceFn]).toHaveBeenCalledTimes(1);
    });

    it.each([
      ['a section that does not exist', null],
      ['the master bundle section', { ...okRow, cFoldertype: 'MB', nOwnerid: null }],
      ['a personal files section', { ...okRow, cFoldertype: 'CF' }],
      ['a section of a case the caller is not an active member of', { ...okRow, bMember: false }],
      ['a target folder of another section', { ...okRow, bFolderOk: false }],
      ['a document of another case, or of another person\'s personal section', { ...okRow, nDocs: 1 }],
      ['a folder of another case, or of another person\'s personal section', { ...okRow, nFolders: 0 }],
    ])('refuses %s with 403 and does not run the procedure', async (_what, row) => {
      const ctx = make(row);
      await expect(run(ctx)).rejects.toBeInstanceOf(ForbiddenException);
      await expect(run(ctx)).rejects.toMatchObject({ response: { msg: -1, value: 'You are not permitted to change this bundle' } });
      expect(ctx.service[serviceFn]).not.toHaveBeenCalled();
    });

    it('lets a platform admin through without a team row', async () => {
      const ctx = make({ ...okRow, bMember: false, bAdmin: true, nOwnerid: OTHER });
      await expect(run(ctx)).resolves.toMatchObject({ msg: 1 });
    });

    it.each([
      ['an id list that is not a Postgres array', { jFiles: `${DOC_A}` }],
      ['an id that is not a uuid', { jFiles: `{${DOC_A},1) or (1=1}` }],
      ['a folder list that is not a Postgres array', { jFolders: '[1]' }],
      ['no documents and no folders', { jFiles: '{}', jFolders: '{}' }],
      ['a target folder that is not a uuid', { nBundleid: 'x' }],
    ])('answers 400 for %s, before any look-up', async (_what, change) => {
      const ctx = make();
      await expect(run(ctx, { ...body(), ...change })).rejects.toBeInstanceOf(BadRequestException);
      expect(ctx.db.rowQuery).not.toHaveBeenCalled();
      expect(ctx.service[serviceFn]).not.toHaveBeenCalled();
    });

    it('refuses a request with no section or no caller, before any look-up', async () => {
      const ctx = make();
      await expect(run(ctx, { ...body(), nSectionid: undefined })).rejects.toBeInstanceOf(ForbiddenException);
      await expect(run(ctx, { ...body(), nMasterid: undefined })).rejects.toBeInstanceOf(ForbiddenException);
      expect(ctx.db.rowQuery).not.toHaveBeenCalled();
      expect(ctx.service[serviceFn]).not.toHaveBeenCalled();
    });

    it.each(['fail', 'throw'] as const)('answers 500 and runs nothing when the look-up %ss', async (mode) => {
      const ctx = make(mode);
      await expect(run(ctx)).rejects.toBeInstanceOf(InternalServerErrorException);
      expect(ctx.service[serviceFn]).not.toHaveBeenCalled();
    });

    it('treats an absent target folder as the section root', async () => {
      const ctx = make();
      await expect(run(ctx, { ...body(), nBundleid: null })).resolves.toMatchObject({ msg: 1 });
      expect(ctx.db.rowQuery.mock.calls[0][1][2]).toBeNull();
    });
  });

  describe('who may assign into, and unassign from, another person\'s custom bundle', () => {
    const othersBundle = { ...okRow, nOwnerid: OTHER };

    it('assign: an active member of the case may (bundles are shared between colleagues)', async () => {
      const ctx = make(othersBundle);
      await expect(ctx.controller.bundlesAssignment(body() as never)).resolves.toMatchObject({ msg: 1 });
    });

    it('unassign: an ordinary member may not; it deletes folders and assignments', async () => {
      const ctx = make(othersBundle);
      await expect(ctx.controller.bundlesUnAssignment(body() as never)).rejects.toBeInstanceOf(ForbiddenException);
      expect(ctx.service.bundlesUnAssignment).not.toHaveBeenCalled();
    });

    it('unassign: the owner, a Case Admin of the case and a platform admin may', async () => {
      for (const row of [{ ...okRow, nOwnerid: ME.toUpperCase() }, { ...othersBundle, bCaseAdmin: true }, { ...othersBundle, bAdmin: true }]) {
        const ctx = make(row);
        await expect(ctx.controller.bundlesUnAssignment(body() as never)).resolves.toMatchObject({ msg: 1 });
      }
    });

    it('unassign from a shared custom bundle (no owner) needs only membership', async () => {
      const ctx = make({ ...okRow, cFoldertype: 'CO', nOwnerid: null });
      await expect(ctx.controller.bundlesUnAssignment(body() as never)).resolves.toMatchObject({ msg: 1 });
    });
  });

  describe('custombundlesAssignment', () => {
    const custom = (jFiles: unknown) => ({ nMasterid: ME, nSectionid: SECTION, nBundleid: FOLDER, jFiles });

    it('checks the documents named in its own list format, then runs', async () => {
      const ctx = make({ ...okRow, nFolders: 0 });
      await expect(ctx.controller.custombundlesAssignment(custom(JSON.stringify([[DOC_A, '1-2'], [DOC_B, '3']])) as never)).resolves.toMatchObject({ msg: 1 });
      expect(ctx.db.rowQuery.mock.calls[0][1].slice(0, 5)).toEqual([ME, SECTION, FOLDER, [DOC_A, DOC_B], []]);
    });

    it('refuses a document of another case', async () => {
      const ctx = make({ ...okRow, nDocs: 1, nFolders: 0 });
      await expect(ctx.controller.custombundlesAssignment(custom(JSON.stringify([[DOC_A, '1-2'], [DOC_B, '3']])) as never)).rejects.toBeInstanceOf(ForbiddenException);
      expect(ctx.service.custombundlesAssignment).not.toHaveBeenCalled();
    });

    it.each([
      ['text that is not JSON', 'nope'],
      ['a flat list', JSON.stringify([DOC_A])],
      ['an id that is not a uuid', JSON.stringify([['1', '1-2']])],
      ['a page range with other characters', JSON.stringify([[DOC_A, "1'); select 1 --"]])],
      ['an empty list', '[]'],
    ])('answers 400 for %s', async (_what, jFiles) => {
      const ctx = make();
      await expect(ctx.controller.custombundlesAssignment(custom(jFiles) as never)).rejects.toBeInstanceOf(BadRequestException);
      expect(ctx.db.rowQuery).not.toHaveBeenCalled();
      expect(ctx.service.custombundlesAssignment).not.toHaveBeenCalled();
    });

    it('reads the ids of the list, lower-cased and without repeats', () => {
      expect(customBundleFileIds(JSON.stringify([[DOC_A.toUpperCase(), '1'], [DOC_A, null], [DOC_B]]))).toEqual([DOC_A, DOC_B]);
      expect(customBundleFileIds(undefined)).toBeNull();
    });
  });

  it('the look-up counts only documents and folders of the target section\'s own case', () => {
    expect(ASSIGN_BUNDLE_ACCESS_SQL).toContain('ss."nCaseid" = s."nCaseid"');
    expect(ASSIGN_BUNDLE_ACCESS_SQL).toContain('fs."nCaseid" = s."nCaseid"');
    expect(ASSIGN_BUNDLE_ACCESS_SQL).toContain(`tr."cStatus" = 'A'`);
  });
});
