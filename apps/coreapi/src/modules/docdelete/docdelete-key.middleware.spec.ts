jest.mock('@app/permissions', () => ({ oneCaseOf: jest.fn() }));
jest.mock('../team/people-card.middleware', () => ({ NOT_CASE_ADMIN: 'not_case_admin', missingPeopleKey: jest.fn() }));

import { oneCaseOf } from '@app/permissions';
import { missingPeopleKey } from '../team/people-card.middleware';
import { DOC_DELETE_DENIED, DOC_DELETE_KEY, DOC_DELETE_NOT_ONE_CASE, DocDeleteKeyMiddleware } from './docdelete-key.middleware';

const CASE = '11111111-1111-1111-1111-111111111111';
const ME = 'c0000000-0000-0000-0000-00000000000a';
const SEC = '5e000000-0000-0000-0000-000000000001';
const DIR = 'b0000000-0000-0000-0000-000000000001';
const DOC = 'd0000000-0000-0000-0000-000000000001';

function reqOf(body: Record<string, unknown>, isAdmin = false) {
  return { body, isAdmin } as never;
}
function resOf() {
  const res: { statusCode?: number; payload?: unknown; status: (c: number) => unknown; json: (p: unknown) => unknown } = {
    status(c: number) { res.statusCode = c; return res; },
    json(p: unknown) { res.payload = p; return res; },
  };
  return res;
}

describe('DocDeleteKeyMiddleware', () => {
  const oneCase = oneCaseOf as jest.Mock;
  const missing = missingPeopleKey as jest.Mock;
  beforeEach(() => { oneCase.mockReset(); missing.mockReset(); });

  it('the key is docs.delete_files_and_folders, with its own sentence', () => {
    expect(DOC_DELETE_KEY).toBe('docs.delete_files_and_folders');
    expect(DOC_DELETE_DENIED[DOC_DELETE_KEY]).toBe('You do not have permission to delete files, folders or sections in this case.');
  });

  it('a super admin goes through without any check', async () => {
    const next = jest.fn();
    await new DocDeleteKeyMiddleware({} as never).use(reqOf({ nCaseid: CASE }, true), resOf() as never, next);
    expect(next).toHaveBeenCalled();
    expect(oneCase).not.toHaveBeenCalled();
    expect(missing).not.toHaveBeenCalled();
  });

  it('a Case Admin with View case and the delete key goes through; the picked lists are left to the database', async () => {
    oneCase.mockResolvedValue(CASE);
    missing.mockResolvedValue(null);
    const next = jest.fn();
    const body = { nCaseid: CASE, jSections: [SEC], jFolders: [DIR], jFiles: [DOC], nMasterid: ME };
    await new DocDeleteKeyMiddleware({} as never).use(reqOf(body), resOf() as never, next);
    expect(next).toHaveBeenCalled();
    expect(oneCase.mock.calls[0][1]).toEqual({ nCaseid: CASE, nMasterid: ME });
    expect(missing).toHaveBeenCalledWith(expect.anything(), CASE, ME, ['docs.delete_files_and_folders']);
  });

  it('a body that smuggles a single id of another case is refused with the one-case sentence', async () => {
    oneCase.mockResolvedValue('none');
    const res = resOf();
    const next = jest.fn();
    await new DocDeleteKeyMiddleware({} as never).use(reqOf({ nCaseid: CASE, nSectionid: SEC, nMasterid: ME }), res as never, next);
    expect(next).not.toHaveBeenCalled();
    expect(res.statusCode).toBe(403);
    expect(res.payload).toMatchObject({ msg: -1, value: DOC_DELETE_NOT_ONE_CASE, cCode: 'permission_denied' });
  });

  it('no case, or a case that is not an id: refused before any look-up', async () => {
    for (const body of [{ nMasterid: ME, jFiles: [DOC] }, { nCaseid: 'x; drop', nMasterid: ME }]) {
      const res = resOf();
      const next = jest.fn();
      await new DocDeleteKeyMiddleware({} as never).use(reqOf(body), res as never, next);
      expect(next).not.toHaveBeenCalled();
      expect(res.statusCode).toBe(403);
    }
    expect(oneCase).not.toHaveBeenCalled();
  });

  it('not a Case Admin of the case: Case Admin rights required', async () => {
    oneCase.mockResolvedValue(CASE);
    missing.mockResolvedValue('not_case_admin');
    const res = resOf();
    const next = jest.fn();
    await new DocDeleteKeyMiddleware({} as never).use(reqOf({ nCaseid: CASE, nMasterid: ME }), res as never, next);
    expect(next).not.toHaveBeenCalled();
    expect(res.statusCode).toBe(403);
    expect(res.payload).toMatchObject({ msg: -1, value: 'Case Admin rights required' });
  });

  it('the key off: the key sentence and the key, for the dialog to say', async () => {
    oneCase.mockResolvedValue(CASE);
    missing.mockResolvedValue('docs.delete_files_and_folders');
    const res = resOf();
    await new DocDeleteKeyMiddleware({} as never).use(reqOf({ nCaseid: CASE, nMasterid: ME }), res as never, jest.fn());
    expect(res.statusCode).toBe(403);
    expect(res.payload).toEqual({ msg: -1, value: 'You do not have permission to delete files, folders or sections in this case.',
      message: 'You do not have permission to delete files, folders or sections in this case.', cCode: 'permission_denied',
      cKey: 'docs.delete_files_and_folders' });
  });

  it('View case off: its own sentence', async () => {
    oneCase.mockResolvedValue(CASE);
    missing.mockResolvedValue('case.view_case');
    const res = resOf();
    await new DocDeleteKeyMiddleware({} as never).use(reqOf({ nCaseid: CASE, nMasterid: ME }), res as never, jest.fn());
    expect(res.payload).toMatchObject({ value: 'You do not have permission to view this case.', cKey: 'case.view_case' });
  });

  it('a check that cannot be read or throws: 503, never let through', async () => {
    oneCase.mockResolvedValueOnce('down');
    const r1 = resOf();
    const n1 = jest.fn();
    await new DocDeleteKeyMiddleware({} as never).use(reqOf({ nCaseid: CASE, nMasterid: ME }), r1 as never, n1);
    expect(n1).not.toHaveBeenCalled();
    expect(r1.statusCode).toBe(503);

    oneCase.mockRejectedValueOnce(new Error('db'));
    const r2 = resOf();
    const n2 = jest.fn();
    await new DocDeleteKeyMiddleware({} as never).use(reqOf({ nCaseid: CASE, nMasterid: ME }), r2 as never, n2);
    expect(n2).not.toHaveBeenCalled();
    expect(r2.statusCode).toBe(503);
  });
});
