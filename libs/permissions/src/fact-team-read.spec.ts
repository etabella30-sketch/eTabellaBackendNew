import { DomainError, RowQuery } from '@app/api-kernel';

import { CASE_OBJECTS_ACCESS_SQL } from './case-object-change';
import { FACT_OWNER_SESSION_ASSIGNED_SQL } from './case-membership';
import { factTeamRead, factTeamReaders } from './fact-audience';

/*
 * Task 24 fix round 1 (I2 / C1, controller ruling): the FACT read rule the owner approved in Task 20 fix round 3 B2
 * ("team only" + the own-work exception + the access limit following the switch), as one function over the ROW_QUERY
 * port, so socket-app's FACT room join, its re-check and the comment fan-out to U rooms all apply the same rule.
 * The view rule (FACT_VIEW_SQL / FACT_VIEWERS_SQL) is checked by the caller first; this is the team part.
 */

const FACT = '5d0c5b2e-2b9e-4c7e-8f0a-1a2b3c4d5e6f';
const CASE = '6c3da821-9d87-4d9b-95c3-1c6e870d07fb';
const A = '043c3b64-0e14-494d-af52-eeff4cc407f5';
const B = '9d1f5f0a-52c1-4c3c-9d0e-6f6f0a1b2c3d';
const C = '7a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d';

type Who = { bAdmin?: boolean; bMember?: boolean; bEnded?: boolean; bOwnerAssigned?: boolean; nCaseid?: string | null; fail?: 'access' | 'owner' };

/** A database that answers CASE_OBJECTS_ACCESS_SQL.fact and FACT_OWNER_SESSION_ASSIGNED_SQL per user. */
function world(people: Record<string, Who>) {
  const calls: Array<[string, unknown[]]> = [];
  const db: RowQuery = {
    rows: async (sql, params) => {
      calls.push([sql === CASE_OBJECTS_ACCESS_SQL.fact ? 'access' : sql === FACT_OWNER_SESSION_ASSIGNED_SQL ? 'owner' : 'other', [...params]]);
      if (sql === CASE_OBJECTS_ACCESS_SQL.fact) {
        const [user, ids] = params as [string, string[]];
        const p = people[user] ?? {};
        if (p.fail === 'access') throw new DomainError('upstream', 'row_query_failed');
        const nCaseid = p.nCaseid === undefined ? CASE : p.nCaseid;
        return [{ nRefid: ids[0], nCaseid, bAdmin: p.bAdmin === true, bMember: p.bMember === true, bEnded: p.bEnded === true }] as never;
      }
      if (sql === FACT_OWNER_SESSION_ASSIGNED_SQL) {
        const [user] = params as [string];
        const p = people[user] ?? {};
        if (p.fail === 'owner') throw new DomainError('upstream', 'row_query_failed');
        return [{ nCaseid: CASE, bOwnerAssigned: p.bOwnerAssigned === true }] as never;
      }
      throw new Error(`unexpected sql ${sql}`);
    },
  };
  return { db, calls };
}

describe('factTeamRead: the Task 20 B2 FACT read rule (team part) for one user', () => {
  it('an active member of the fact\'s case reads it; the existing texts are asked, the fact id lower-cased', async () => {
    const w = world({ [A]: { bMember: true } });
    await expect(factTeamRead(w.db, FACT.toUpperCase(), A, true)).resolves.toEqual({ ok: true, nCaseid: CASE, ended: false });
    expect(w.calls).toEqual([['access', [A, [FACT]]]]);
  });

  it('an inactive or removed member (no active row) who does not own the fact is refused, reason revoked', async () => {
    const w = world({ [A]: { bMember: false } });
    await expect(factTeamRead(w.db, FACT, A, true)).resolves.toEqual({ ok: false, nCaseid: CASE, ended: false });
    expect(w.calls.map((c) => c[0])).toEqual(['access', 'owner']);
  });

  it('a never-member share recipient (no row, no assignment as owner) is refused', async () => {
    const w = world({ [B]: {} });
    await expect(factTeamRead(w.db, FACT, B, false)).resolves.toMatchObject({ ok: false, ended: false });
  });

  it('own-work exception: the owner assigned to a session of the case reads it with no team row', async () => {
    const w = world({ [A]: { bOwnerAssigned: true } });
    await expect(factTeamRead(w.db, FACT, A, true)).resolves.toEqual({ ok: true, nCaseid: CASE, ended: false });
    expect(w.calls).toEqual([['access', [A, [FACT]]], ['owner', [A, FACT]]]);
  });

  it('the access limit follows the switch: an ended member is refused (ended) with it on, kept with it off', async () => {
    const w = world({ [A]: { bMember: true, bEnded: true } });
    await expect(factTeamRead(w.db, FACT, A, true)).resolves.toEqual({ ok: false, nCaseid: CASE, ended: true });
    await expect(factTeamRead(w.db, FACT, A, false)).resolves.toEqual({ ok: true, nCaseid: CASE, ended: false });
  });

  it('an ended owner-assigned person is refused with the switch on', async () => {
    const w = world({ [A]: { bOwnerAssigned: true, bEnded: true } });
    await expect(factTeamRead(w.db, FACT, A, true)).resolves.toMatchObject({ ok: false, ended: true });
  });

  it('a platform admin reads it (no owner look-up, no limit)', async () => {
    const w = world({ [A]: { bAdmin: true, bEnded: true } });
    await expect(factTeamRead(w.db, FACT, A, true)).resolves.toMatchObject({ ok: true, ended: false });
    expect(w.calls).toHaveLength(1);
  });

  it('a fact with no case (or unknown) refuses a non-admin without the owner look-up', async () => {
    const w = world({ [A]: { bMember: true, nCaseid: null } });
    await expect(factTeamRead(w.db, FACT, A, true)).resolves.toEqual({ ok: false, nCaseid: '', ended: false });
    expect(w.calls).toHaveLength(1);
  });

  it('ids that are not uuids: refused without a read', async () => {
    const w = world({});
    await expect(factTeamRead(w.db, 'nope', A, true)).resolves.toEqual({ ok: false, nCaseid: '', ended: false });
    await expect(factTeamRead(w.db, FACT, 'x', true)).resolves.toEqual({ ok: false, nCaseid: '', ended: false });
    expect(w.calls).toEqual([]);
  });

  it('a failed look-up throws as the port does (the caller decides: keep the room / send nothing)', async () => {
    await expect(factTeamRead(world({ [A]: { fail: 'access' } }).db, FACT, A, true)).rejects.toMatchObject({ code: 'upstream' });
    await expect(factTeamRead(world({ [A]: { fail: 'owner' } }).db, FACT, A, true)).rejects.toMatchObject({ code: 'upstream' });
  });
});

describe('factTeamReaders: the comment fan-out audience', () => {
  it('keeps the active member and the own-work owner, drops the inactive member, the never-member and the ended person', async () => {
    const w = world({ [A]: { bMember: true }, [B]: {}, [C]: { bMember: true, bEnded: true } });
    const OWN = 'aaaaaaaa-1111-4222-8333-444444444444';
    const people = { ...w };
    const db: RowQuery = {
      rows: (sql, params) => ((params as unknown[])[0] === OWN
        ? (sql === CASE_OBJECTS_ACCESS_SQL.fact
          ? Promise.resolve([{ nRefid: FACT, nCaseid: CASE, bAdmin: false, bMember: false, bEnded: false }] as never)
          : Promise.resolve([{ nCaseid: CASE, bOwnerAssigned: true }] as never))
        : people.db.rows(sql, params)),
    };
    await expect(factTeamReaders(db, FACT, [A, B, C, OWN], true)).resolves.toEqual({ readers: [A, OWN], failed: 0 });
  });

  it('fails closed per person: a recipient whose look-up fails is not sent to; the confirmed ones still are', async () => {
    const w = world({ [A]: { bMember: true }, [B]: { fail: 'access' } });
    await expect(factTeamReaders(w.db, FACT, [A, B], true)).resolves.toEqual({ readers: [A], failed: 1 });
  });

  it('nobody for a fact id that is not a uuid or an empty list, without a read; non-uuid recipients are dropped', async () => {
    const w = world({ [A]: { bMember: true } });
    await expect(factTeamReaders(w.db, 'nope', [A], true)).resolves.toEqual({ readers: [], failed: 0 });
    await expect(factTeamReaders(w.db, FACT, [], true)).resolves.toEqual({ readers: [], failed: 0 });
    await expect(factTeamReaders(w.db, FACT, ['x', A], true)).resolves.toEqual({ readers: [A], failed: 0 });
    expect(w.calls).toHaveLength(1);
  });
});
