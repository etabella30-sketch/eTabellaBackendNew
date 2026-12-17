jest.mock('@app/permissions', () => ({ oneCaseOf: jest.fn() }));
jest.mock('../team/people-card.middleware', () => ({ NOT_CASE_ADMIN: 'not_case_admin', missingPeopleKey: jest.fn() }));

import { oneCaseOf } from '@app/permissions';
import { missingPeopleKey } from '../team/people-card.middleware';
import { OCR_KEY, OCR_DENIED, OCR_NOT_ONE_CASE, OcrKeyMiddleware } from './ocr-key.middleware';

const CASE = '11111111-1111-1111-1111-111111111111';
const ME = 'c0000000-0000-0000-0000-00000000000a';
const SEC = '5e000000-0000-0000-0000-000000000001';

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

describe('OcrKeyMiddleware', () => {
  const oneCase = oneCaseOf as jest.Mock;
  const missing = missingPeopleKey as jest.Mock;
  beforeEach(() => { oneCase.mockReset(); missing.mockReset(); });

  it('the key is docs.run_ocr', () => {
    expect(OCR_KEY).toBe('docs.run_ocr');
    expect(OCR_DENIED[OCR_KEY]).toBe('You do not have permission to run OCR in this case.');
  });

  it('a super admin goes through without any check', async () => {
    const next = jest.fn();
    await new OcrKeyMiddleware({} as never).use(reqOf({ nCaseid: CASE }, true), resOf() as never, next);
    expect(next).toHaveBeenCalled();
    expect(oneCase).not.toHaveBeenCalled();
  });

  it('a Case Admin with View case and Run OCR on goes through; the case is read from every id but the picked files', async () => {
    oneCase.mockResolvedValue(CASE);
    missing.mockResolvedValue(null);
    const next = jest.fn();
    const body = { nCaseid: CASE, nSectionid: SEC, jFiles: [SEC], nMasterid: ME };
    await new OcrKeyMiddleware({} as never).use(reqOf(body), resOf() as never, next);
    expect(next).toHaveBeenCalled();
    expect(oneCase.mock.calls[0][1]).toEqual({ nCaseid: CASE, nSectionid: SEC, nMasterid: ME });
    expect(missing).toHaveBeenCalledWith(expect.anything(), CASE, ME, ['docs.run_ocr']);
  });

  it('no case named: refused', async () => {
    const res = resOf();
    const next = jest.fn();
    await new OcrKeyMiddleware({} as never).use(reqOf({ nSectionid: SEC, nMasterid: ME }), res as never, next);
    expect(next).not.toHaveBeenCalled();
    expect(res.statusCode).toBe(403);
    expect(oneCase).not.toHaveBeenCalled();
  });

  it('ids in another case than nCaseid: refused with the one-case sentence', async () => {
    oneCase.mockResolvedValue('none');
    const res = resOf();
    const next = jest.fn();
    await new OcrKeyMiddleware({} as never).use(reqOf({ nCaseid: CASE, nSectionid: SEC, nMasterid: ME }), res as never, next);
    expect(next).not.toHaveBeenCalled();
    expect(res.statusCode).toBe(403);
    expect(res.payload).toMatchObject({ msg: -1, value: OCR_NOT_ONE_CASE, cCode: 'permission_denied' });
  });

  it('the check cannot be read: 503 try again, never let through', async () => {
    oneCase.mockResolvedValue('down');
    const res = resOf();
    const next = jest.fn();
    await new OcrKeyMiddleware({} as never).use(reqOf({ nCaseid: CASE, nMasterid: ME }), res as never, next);
    expect(next).not.toHaveBeenCalled();
    expect(res.statusCode).toBe(503);
  });

  it('not a Case Admin: Case Admin rights required', async () => {
    oneCase.mockResolvedValue(CASE);
    missing.mockResolvedValue('not_case_admin');
    const res = resOf();
    const next = jest.fn();
    await new OcrKeyMiddleware({} as never).use(reqOf({ nCaseid: CASE, nMasterid: ME }), res as never, next);
    expect(next).not.toHaveBeenCalled();
    expect(res.statusCode).toBe(403);
    expect(res.payload).toMatchObject({ msg: -1, value: 'Case Admin rights required', message: 'Case Admin rights required' });
  });

  it('Run OCR off: the key sentence and the key, for the dialog to say', async () => {
    oneCase.mockResolvedValue(CASE);
    missing.mockResolvedValue('docs.run_ocr');
    const res = resOf();
    await new OcrKeyMiddleware({} as never).use(reqOf({ nCaseid: CASE, nMasterid: ME }), res as never, jest.fn());
    expect(res.statusCode).toBe(403);
    expect(res.payload).toEqual({ msg: -1, value: 'You do not have permission to run OCR in this case.',
      message: 'You do not have permission to run OCR in this case.', cCode: 'permission_denied', cKey: 'docs.run_ocr' });
  });

  it('View case off: its own sentence', async () => {
    oneCase.mockResolvedValue(CASE);
    missing.mockResolvedValue('case.view_case');
    const res = resOf();
    await new OcrKeyMiddleware({} as never).use(reqOf({ nCaseid: CASE, nMasterid: ME }), res as never, jest.fn());
    expect(res.payload).toMatchObject({ value: 'You do not have permission to view this case.', cKey: 'case.view_case' });
  });

  it('a check that throws refuses with 503', async () => {
    oneCase.mockRejectedValue(new Error('db'));
    const res = resOf();
    const next = jest.fn();
    await new OcrKeyMiddleware({} as never).use(reqOf({ nCaseid: CASE, nMasterid: ME }), res as never, next);
    expect(next).not.toHaveBeenCalled();
    expect(res.statusCode).toBe(503);
  });
});
