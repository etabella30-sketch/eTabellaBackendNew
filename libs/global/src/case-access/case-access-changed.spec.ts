import {
  announceCaseAccessChanged, CASE_ACCESS_CHANGED_MAX_USERS, CASE_ACCESS_CHANGED_TOPIC, caseAccessChangedMessage, readCaseAccessChanged,
} from './case-access-changed';

const CASE = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
const U1 = '11111111-1111-4111-8111-111111111111';
const U2 = '22222222-2222-4222-8222-222222222222';

describe('CASE-ACCESS-CHANGED message (Task 24)', () => {
  it('topic name', () => expect(CASE_ACCESS_CHANGED_TOPIC).toBe('CASE-ACCESS-CHANGED'));

  it('builds { nCaseid, userIds } with lower-case uuids only, duplicates dropped', () => {
    expect(caseAccessChangedMessage(CASE.toUpperCase(), [U1, U1.toUpperCase(), 'x', 7, null, U2]))
      .toEqual({ nCaseid: CASE, userIds: [U1, U2] });
    expect(caseAccessChangedMessage('not-a-case')).toEqual({ nCaseid: null, userIds: [] });
  });

  it('a list too long to be useful becomes "everyone"', () => {
    const many = Array.from({ length: CASE_ACCESS_CHANGED_MAX_USERS + 1 }, (_, i) => `00000000-0000-4000-8000-${String(i).padStart(12, '0')}`);
    expect(caseAccessChangedMessage(CASE, many).userIds).toEqual([]);
    expect(readCaseAccessChanged({ nCaseid: CASE, userIds: many })?.userIds).toEqual([]);
  });

  it('reads the message, plain or wrapped in { value }, and refuses what is not one', () => {
    expect(readCaseAccessChanged({ nCaseid: CASE, userIds: [U1] })).toEqual({ nCaseid: CASE, userIds: [U1] });
    expect(readCaseAccessChanged({ value: { nCaseid: CASE, userIds: [U2] } })).toEqual({ nCaseid: CASE, userIds: [U2] });
    expect(readCaseAccessChanged({ nCaseid: CASE })).toEqual({ nCaseid: CASE, userIds: [] });
    expect(readCaseAccessChanged({ userIds: 'x' })).toEqual({ nCaseid: null, userIds: [] });
    for (const bad of [null, undefined, 'x', 7, [U1]]) expect(readCaseAccessChanged(bad)).toBeNull();
  });

  it('announce sends on the topic and resolves true', async () => {
    const sendMessage = jest.fn().mockResolvedValue(true);
    await expect(announceCaseAccessChanged({ sendMessage }, CASE, [U1])).resolves.toBe(true);
    expect(sendMessage).toHaveBeenCalledWith(CASE_ACCESS_CHANGED_TOPIC, { nCaseid: CASE, userIds: [U1] });
  });

  it('announce never throws: no sender, a sender that throws or rejects; one warn line without ids', async () => {
    const warn = jest.fn();
    await expect(announceCaseAccessChanged(undefined, CASE, [U1], { warn })).resolves.toBe(false);
    await expect(announceCaseAccessChanged({ sendMessage: () => { throw new Error('no kafka'); } }, CASE, [U1], { warn })).resolves.toBe(false);
    await expect(announceCaseAccessChanged({ sendMessage: () => Promise.reject(new Error('broker down')) }, CASE, [U1], { warn })).resolves.toBe(false);
    expect(warn).toHaveBeenCalledTimes(2);
    expect(warn.mock.calls.join(' ')).not.toContain(U1);
    await expect(announceCaseAccessChanged({ sendMessage: () => Promise.reject(new Error('x')) }, CASE, [U1], { warn: () => { throw new Error('log'); } })).resolves.toBe(false);
  });
});
