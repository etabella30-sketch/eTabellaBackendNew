import { ForbiddenException, InternalServerErrorException } from '@nestjs/common';
import { FACT_LINKS_SQL } from '@app/permissions';
import { SESSION_ACCESS_SQL } from '../../events/realtime-socket-access';
import { assertCanCreateFact, FACT_CREATE_TARGET_SQL } from './fact-create-gate';

/*
 * Task 31 fix round 3 (I4 + out of scope 1) through this host's gate, with the whole insertfact body as the fact service
 * hands it: an assignee may not attach documents, tasks or contacts (403 before any write); for a member every link
 * must be of the request's case (tasks: editable by the caller), else 403; a failed look-up is 500.
 */
const ME = '11111111-1111-4111-8111-111111111111';
const CASE = '22222222-2222-4222-8222-222222222222';
const SES = '33333333-3333-4333-8333-333333333333';
const DOC = '44444444-4444-4444-8444-444444444444';
const TASK = '55555555-5555-4555-8555-555555555555';
const CONTACT = '66666666-6666-4666-8666-666666666666';

function db(bMember: boolean, links: { nDocs: number; nTasks: number; nContacts: number } | 'fail' = { nDocs: 0, nTasks: 0, nContacts: 0 }) {
  return {
    rowQuery: jest.fn(async (text: string) => {
      if (text === FACT_CREATE_TARGET_SQL) {
        return { success: true, data: [{ nCaseid: CASE, bCase: true, bMember, bDocInCase: true, bSessionInCase: true, bAssignedSession: !bMember }] };
      }
      if (text === SESSION_ACCESS_SQL) return { success: true, data: [{ '?column?': 1 }] };
      if (text === FACT_LINKS_SQL) return links === 'fail' ? { success: false, error: 'db down' } : { success: true, data: [links] };
      return { success: true, data: [] };
    }),
  } as any;
}
const user = { userId: ME } as any;
const OPT = { allowSessionAssignee: true };
/** An InsertFact body as the RT page sends it. */
const fact = (over: Record<string, unknown> = {}) => ({
  nCaseid: CASE, nSesid: SES, nMasterid: ME, cFtype: 'F', jFl: '[]', jTasks: '[]', jContacts: '[]', jUsers: '[]', ...over,
});
const linkCalls = (d: any) => d.rowQuery.mock.calls.filter((c: any[]) => c[0] === FACT_LINKS_SQL);

describe('realtime fact create gate: link fields (Task 31 fix round 3, I4 + out of scope 1)', () => {
  it('an assignee with empty link fields is served', async () => {
    await expect(assertCanCreateFact(db(false), user, fact(), OPT)).resolves.toBeUndefined();
  });

  it.each([
    ['a document link (jFl)', { jFl: JSON.stringify([[DOC, { type: 'F' }, [], []]]) }],
    ['a task (jTasks)', { jTasks: JSON.stringify([TASK]) }],
    ['a contact (jContacts)', { jContacts: JSON.stringify([CONTACT]) }],
    ['a document (nBDid)', { nBDid: DOC }],
  ])('an assignee is refused (403) when sending %s, with no link look-up', async (_n, extra) => {
    const d = db(false, { nDocs: 1, nTasks: 1, nContacts: 1 });
    await expect(assertCanCreateFact(d, user, fact(extra), OPT)).rejects.toBeInstanceOf(ForbiddenException);
    expect(linkCalls(d)).toHaveLength(0);
  });

  it('a member: links of the case are served; one of another case (or a task not theirs) is 403', async () => {
    const body = fact({ jFl: JSON.stringify([[DOC, {}, [], []]]), jTasks: JSON.stringify([TASK]), jContacts: JSON.stringify([CONTACT]) });
    await expect(assertCanCreateFact(db(true, { nDocs: 1, nTasks: 1, nContacts: 1 }), user, body)).resolves.toBeUndefined();
    await expect(assertCanCreateFact(db(true, { nDocs: 0, nTasks: 1, nContacts: 1 }), user, body)).rejects.toBeInstanceOf(ForbiddenException);
    await expect(assertCanCreateFact(db(true, { nDocs: 1, nTasks: 0, nContacts: 1 }), user, body)).rejects.toBeInstanceOf(ForbiddenException);
    await expect(assertCanCreateFact(db(true, { nDocs: 1, nTasks: 1, nContacts: 0 }), user, body)).rejects.toBeInstanceOf(ForbiddenException);
  });

  it('a failed link look-up is 500, never a pass', async () => {
    await expect(assertCanCreateFact(db(true, 'fail'), user, fact({ jTasks: JSON.stringify([TASK]) }))).rejects.toBeInstanceOf(InternalServerErrorException);
  });
});
