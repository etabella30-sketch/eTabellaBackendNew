import { ForbiddenException, InternalServerErrorException, Logger } from '@nestjs/common';
import { FACT_EDIT_TARGET_SQL, FACT_LINKS_SQL } from '@app/permissions';
import { FactService } from './fact.service';
import { FactController } from '../../controllers/fact/fact.controller';

/*
 * Task 31 fix round 4 (Medium open item): fact/quickfactupdate. realtime.et_fact_quick_update deletes and rewrites the
 * fact's FMContact from jContacts by nFSid alone. After the edit right (bCanEdit), the contacts it would ADD must be of
 * the fact's case (FACT_LINKS_SQL, as create), and a session assignee (no active team row) may only edit their own
 * unshared fact and send no contact. 403 / 500 before the write.
 */
const ME = '11111111-1111-4111-8111-111111111111';
const FACT = '55555555-5555-4555-8555-555555555555';
const CASE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const CONTACT = '77777777-7777-4777-8777-777777777777';

const UPDATED = [{ msg: 1, value: 'Updated', nFSid: FACT }];
const memberRow = { nCaseid: CASE, bOwner: true, bMember: true, bShared: false, jDocs: [], jTasks: [], jContacts: [] };

function build(target: object | 'fail', counts: object | 'fail' = { nDocs: 0, nTasks: 0, nContacts: 0 }) {
  const db = {
    executeRef: jest.fn(async (name: string) => {
      if (name === 'fact_permissions') return { success: true, data: [[{ nFSid: FACT, bCanView: true, bCanEdit: true }]] };
      if (name === 'fact_quick_update') return { success: true, data: [UPDATED] };
      return { success: true, data: [[]] };
    }),
    rowQuery: jest.fn(async (text: string) => {
      if (text === FACT_EDIT_TARGET_SQL) return target === 'fail' ? { success: false, error: 'db down' } : { success: true, data: [target] };
      if (text === FACT_LINKS_SQL) return counts === 'fail' ? { success: false, error: 'db down' } : { success: true, data: [counts] };
      return { success: true, data: [] };
    }),
  };
  return { svc: new FactService(db as any, {} as any), db };
}
const body = (contacts: unknown[] = []) => ({
  nFSid: FACT, nMasterid: ME, nColorid: null, jTexts: '["changed"]', jIssue: '[]', jContacts: JSON.stringify(contacts),
  cIsNote: 'N', nPage: 1, nLine: 1,
}) as any;
const user = { userId: ME, isAdmin: false };
const wrote = (db: any) => db.executeRef.mock.calls.some((c: any[]) => c[0] === 'fact_quick_update');
const linkCall = (db: any) => db.rowQuery.mock.calls.find((c: any[]) => c[0] === FACT_LINKS_SQL);

describe('fact/quickfactupdate: contacts of the edit (Task 31 fix round 4)', () => {
  beforeEach(() => jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined));
  afterEach(() => jest.restoreAllMocks());

  it('a member adding a contact of another case gets 403 and nothing is written', async () => {
    const { svc, db } = build(memberRow, { nDocs: 0, nTasks: 0, nContacts: 0 });
    await expect(svc.quickfactUpdate(body([CONTACT]), user)).rejects.toBeInstanceOf(ForbiddenException);
    expect(wrote(db)).toBe(false);
    expect(linkCall(db)?.[1]).toEqual([CASE, ME, [], [], [CONTACT], false]);
  });

  it('a member adding a contact of the case is served', async () => {
    const { svc, db } = build(memberRow, { nDocs: 0, nTasks: 0, nContacts: 1 });
    await expect(svc.quickfactUpdate(body([CONTACT]), user)).resolves.toEqual(UPDATED);
    expect(wrote(db)).toBe(true);
  });

  it('a session assignee may not add a contact, nor edit their own shared fact', async () => {
    for (const [row, contacts] of [[{ ...memberRow, bMember: false }, [CONTACT]], [{ ...memberRow, bMember: false, bShared: true }, []]] as const) {
      const { svc, db } = build(row, { nDocs: 0, nTasks: 0, nContacts: 1 });
      await expect(svc.quickfactUpdate(body([...contacts]), user)).rejects.toBeInstanceOf(ForbiddenException);
      expect(wrote(db)).toBe(false);
    }
  });

  it('a session assignee edits the note of their own unshared fact', async () => {
    const { svc, db } = build({ ...memberRow, bMember: false });
    await expect(svc.quickfactUpdate(body(), user)).resolves.toEqual(UPDATED);
    expect(wrote(db)).toBe(true);
  });

  it('a failed look-up is 500 and nothing is written', async () => {
    const { svc, db } = build('fail');
    await expect(svc.quickfactUpdate(body(), user)).rejects.toBeInstanceOf(InternalServerErrorException);
    expect(wrote(db)).toBe(false);
  });

  it('the route hands the token user to the check (a platform admin asks with $6 true)', async () => {
    const { svc, db } = build({ ...memberRow, bMember: false }, { nDocs: 0, nTasks: 0, nContacts: 0 });
    const req = { user: { userId: ME, isAdmin: true } } as any;
    await expect(new FactController(svc).quickfactupdate(body([CONTACT]), req)).rejects.toBeInstanceOf(ForbiddenException);
    expect(linkCall(db)?.[1]).toEqual([CASE, ME, [], [], [CONTACT], true]);
  });
});
