/**
 * Task 31 fix round 4 (Medium open item): factsheet/save rewrites the fact's FMLinks (jFl), FMTasks (jTasks) and
 * FMContact (jContacts) by nFSid alone. Before et_factsheet_submit runs, the ids it would ADD must be of the fact's case
 * (tasks: editable by the caller; FACT_LINKS_SQL, as create), and a session assignee (no active team row) may only edit
 * their own unshared fact and send no link field. A refusal writes nothing.
 */
import { Logger } from '@nestjs/common';
import { FACT_EDIT_REFUSED, FACT_EDIT_TARGET_SQL, FACT_LINKS_SQL, type FactEditTargetRow } from '@app/permissions';
import { FactsheetService } from './factsheet.service';
import { CALLER, CASE, FACT, ME, happyScript, recordingEvents, SAVE_BODY, scriptedExecutor, scriptedRows } from './testing/conformance';

const DOC = '33333333-3333-4333-8333-333333333333';
const TASK = '66666666-6666-4666-8666-666666666666';
const CONTACT = '77777777-7777-4777-8777-777777777777';

const memberRow: FactEditTargetRow = { nCaseid: CASE, bOwner: true, bMember: true, bShared: false, jDocs: [], jTasks: [], jContacts: [] };
const assigneeRow: FactEditTargetRow = { ...memberRow, bMember: false };

/** A save that only edits the text (no share change), with the given link lists. */
const body = (links: { jFl?: unknown[]; jTasks?: unknown[]; jContacts?: unknown[] } = {}) => ({
  ...SAVE_BODY,
  bIsUserUpdated: false,
  jUsers: undefined,
  jFl: JSON.stringify(links.jFl ?? []),
  jTasks: JSON.stringify(links.jTasks ?? []),
  jContacts: JSON.stringify(links.jContacts ?? []),
});

function build(target: readonly unknown[] | Error, counts: readonly unknown[] | Error = [{ nDocs: 0, nTasks: 0, nContacts: 0 }]) {
  const { sp, calls } = scriptedExecutor(happyScript());
  const { rows, queries } = scriptedRows({ [FACT_EDIT_TARGET_SQL]: target, [FACT_LINKS_SQL]: counts });
  const { events } = recordingEvents();
  return { svc: new FactsheetService(sp, rows, events), calls, queries };
}
const submitted = (calls: { fn: string }[]) => calls.some((c) => c.fn === 'factsheet_submit');

describe('factsheet/save: link fields of the edit (Task 31 fix round 4)', () => {
  beforeEach(() => {
    jest.spyOn(Logger.prototype, 'error').mockImplementation(() => undefined);
    jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
  });
  afterEach(() => jest.restoreAllMocks());

  it('a member adding a document of another case is refused before anything is written', async () => {
    const { svc, calls, queries } = build([memberRow], [{ nDocs: 0, nTasks: 0, nContacts: 0 }]);
    const answer = await svc.save(CALLER, body({ jFl: [{ b: DOC, Linktype: [] }] }));
    expect(answer).toEqual(expect.objectContaining({ msg: -1, value: FACT_EDIT_REFUSED }));
    expect(submitted(calls)).toBe(false);
    expect(queries.find((q) => q.sql === FACT_LINKS_SQL)?.params).toEqual([CASE, ME, [DOC], [], [], false]);
  });

  it('a member adding a task they cannot edit, or a contact of another case, is refused', async () => {
    for (const links of [{ jTasks: [{ t: TASK }] }, { jContacts: [{ c: CONTACT }] }]) {
      const { svc, calls } = build([memberRow], [{ nDocs: 0, nTasks: 0, nContacts: 0 }]);
      expect(await svc.save(CALLER, body(links))).toEqual(expect.objectContaining({ msg: -1, value: FACT_EDIT_REFUSED }));
      expect(submitted(calls)).toBe(false);
    }
  });

  it('a member adding links of the case saves', async () => {
    const { svc, calls } = build([memberRow], [{ nDocs: 1, nTasks: 1, nContacts: 1 }]);
    await svc.save(CALLER, body({ jFl: [{ b: DOC }], jTasks: [{ t: TASK }], jContacts: [{ c: CONTACT }] }));
    expect(submitted(calls)).toBe(true);
  });

  it('a session assignee may not send a link field on their own fact', async () => {
    const { svc, calls } = build([assigneeRow], [{ nDocs: 1, nTasks: 1, nContacts: 1 }]);
    expect(await svc.save(CALLER, body({ jContacts: [{ c: CONTACT }] }))).toEqual(expect.objectContaining({ msg: -1, value: FACT_EDIT_REFUSED }));
    expect(submitted(calls)).toBe(false);
  });

  it('a session assignee may not edit a shared fact, even their own', async () => {
    const { svc, calls } = build([{ ...assigneeRow, bShared: true }]);
    expect(await svc.save(CALLER, body())).toEqual(expect.objectContaining({ msg: -1, value: FACT_EDIT_REFUSED }));
    expect(submitted(calls)).toBe(false);
  });

  it('a session assignee edits the text of their own unshared fact', async () => {
    const { svc, calls } = build([assigneeRow]);
    await svc.save(CALLER, body());
    expect(submitted(calls)).toBe(true);
  });

  describe('Task 31 fix round 5 (R4-I2): the share list (jUsers with bIsUserUpdated, written by et_fact_insert_team)', () => {
    const OTHER = '99999999-9999-4999-8999-999999999999';
    const sharing = (users: unknown[]) => ({ ...body(), bIsUserUpdated: true, jUsers: JSON.stringify(users) });
    const shareWritten = (calls: { fn: string }[]) => calls.some((c) => c.fn === 'fact_insert_team');

    it('a session assignee naming another user is refused and nothing is written (the team rule let it through)', async () => {
      for (const users of [[{ nUserid: OTHER, bCanEdit: false }], [OTHER], [ME, { nUserid: OTHER }]]) {
        const { svc, calls } = build([assigneeRow]);
        expect(await svc.save(CALLER, sharing(users))).toEqual(expect.objectContaining({ msg: -1, value: FACT_EDIT_REFUSED }));
        expect(submitted(calls)).toBe(false);
        expect(shareWritten(calls)).toBe(false);
      }
    });

    it('a session assignee with an empty share list, or one naming only themself, saves', async () => {
      for (const users of [[], [{ nUserid: ME, bCanEdit: true }]]) {
        const { svc, calls } = build([assigneeRow]);
        await svc.save(CALLER, sharing(users));
        expect(submitted(calls)).toBe(true);
      }
    });

    it('a member is unchanged: the share list is written', async () => {
      const { svc, calls } = build([memberRow]);
      await svc.save(CALLER, sharing([{ nUserid: OTHER, bCanEdit: false }]));
      expect(submitted(calls)).toBe(true);
      expect(shareWritten(calls)).toBe(true);
    });
  });

  it('an unreadable link list is refused, and a failed look-up answers the save failure; neither writes', async () => {
    let built = build([memberRow]);
    expect(await built.svc.save(CALLER, { ...body(), jFl: '{nope' })).toEqual(expect.objectContaining({ msg: -1, value: FACT_EDIT_REFUSED }));
    expect(submitted(built.calls)).toBe(false);
    built = build(new Error('db down'));
    expect(await built.svc.save(CALLER, body())).toEqual(expect.objectContaining({ msg: -1, value: 'Failed to save' }));
    expect(submitted(built.calls)).toBe(false);
  });
});
