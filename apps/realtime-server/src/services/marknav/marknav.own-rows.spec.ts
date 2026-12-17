import { MarknavService, OWN_COMPANIES_SQL, OWN_FACTS_SQL, OWN_FACT_LINKS_SQL } from './marknav.service';

/*
 * Task 31 fix round 2 (re-review out of scope 4): the realtime Mark Navigator lists read the caller's facts OR facts
 * shared with them. A caller with no active team row (the interceptor's assigned-only mark; the controller passes
 * ownOnly) gets their own rows only: fact list, facts by company (with its links), the company list and the fact link
 * list. Members (ownOnly false) get the SP answer unchanged. Look-ups that fail answer nothing (fail closed).
 */
const ME = '11111111-1111-4111-8111-111111111111';
const OTHER = '22222222-2222-4222-8222-222222222222';
const SES = '33333333-3333-4333-8333-333333333333';
const F_MINE = 'f1111111-1111-4111-8111-111111111111';
const F_SHARED = 'f2222222-2222-4222-8222-222222222222';
const L_MINE = 'a1111111-1111-4111-8111-111111111111';
const L_SHARED = 'a2222222-2222-4222-8222-222222222222';
const CO_MINE = 'b1111111-1111-4111-8111-111111111111';
const CO_SHARED = 'b2222222-2222-4222-8222-222222222222';

const LIST = [
  [{ nFSid: F_MINE, nUserid: ME }, { nFSid: F_SHARED, nUserid: OTHER }],
  [{ jFSids: [F_MINE, F_SHARED], nIssueid: 'i' }],
  [{ nFSid: F_MINE, nFMLid: L_MINE }, { nFSid: F_SHARED, nFMLid: L_SHARED }],
];
const BY_COMPANY = [
  [{ nFSid: F_MINE, nUserid: ME }, { nFSid: F_SHARED, nUserid: OTHER }],
  [{ jFSids: [F_SHARED], nIssueid: 'i' }],
  [{ nFMLid: L_MINE, cName: 'mine.pdf' }, { nFMLid: L_SHARED, cName: 'secret.pdf' }],
];
const COMPANIES = [{ nCompanyid: CO_MINE, cCompany: 'Mine' }, { nCompanyid: CO_SHARED, cCompany: 'Theirs' }, { nCompanyid: null, cCompany: 'Unassigned' }];
const FACTLINKS = [{ nFSid: F_MINE }, { nFSid: F_SHARED }];

function build(answer: 'ok' | 'fail' = 'ok') {
  const data: Record<string, any> = { navigate_factlist: LIST, navigate_facts_bycompany: BY_COMPANY, navigate_fact_companies: [COMPANIES], marknav_factlinks: [FACTLINKS] };
  const db = {
    executeRef: jest.fn(async (sp: string) => ({ success: true, data: JSON.parse(JSON.stringify(data[sp])) })),
    rowQuery: jest.fn(async (sql: string, p: any[]) => {
      if (answer === 'fail') return { success: false, error: 'x' };
      if (sql === OWN_FACT_LINKS_SQL) return { success: true, data: (p[0] as string[]).filter((l) => l === L_MINE && (p[1] as string[]).includes(F_MINE)).map((nFMLid) => ({ nFMLid })) };
      if (sql === OWN_FACTS_SQL) return { success: true, data: (p[0] as string[]).filter((f) => f === F_MINE && p[1] === ME).map((nFSid) => ({ nFSid })) };
      if (sql === OWN_COMPANIES_SQL) return { success: true, data: p[0] === ME ? [{ nCompanyid: CO_MINE }, { nCompanyid: null }] : [] };
      throw new Error('unexpected');
    }),
  };
  return { svc: new MarknavService(db as any), db };
}

describe('realtime Mark Navigator lists: own rows only for an assigned-only caller (Task 31 fix round 2, out of scope 4)', () => {
  it('members (ownOnly false): every list as the SP answered, no look-up', async () => {
    const { svc, db } = build();
    expect(await svc.getFactlist({ nSesid: SES } as any)).toEqual(LIST);
    expect(await svc.getFactByCompany({ nSesid: SES } as any)).toEqual(BY_COMPANY);
    expect(await svc.getCompanylist({ nSesid: SES } as any)).toEqual(COMPANIES);
    expect(await svc.getFactlinks({ nSesid: SES } as any)).toEqual(FACTLINKS);
    expect(db.rowQuery).not.toHaveBeenCalled();
  });

  it('fact list: my fact, its issue entry and its link only', async () => {
    const { svc } = build();
    expect(await svc.getFactlist({ nSesid: SES } as any, { ownOnly: true, callerId: ME })).toEqual([
      [LIST[0][0]], [{ jFSids: [F_MINE], nIssueid: 'i' }], [LIST[2][0]],
    ]);
  });

  it('facts by company: my fact; the shared fact\'s issue row and document link are gone', async () => {
    const { svc } = build();
    expect(await svc.getFactByCompany({ nSesid: SES } as any, { ownOnly: true, callerId: ME })).toEqual([[BY_COMPANY[0][0]], [], [BY_COMPANY[2][0]]]);
  });

  it('company list: companies of my facts (and Unassigned when mine has none)', async () => {
    const { svc, db } = build();
    expect(await svc.getCompanylist({ nSesid: SES, nBundledetailid: undefined } as any, { ownOnly: true, callerId: ME })).toEqual([COMPANIES[0], COMPANIES[2]]);
    expect(db.rowQuery).toHaveBeenCalledWith(OWN_COMPANIES_SQL, [ME, SES, null]);
  });

  it('fact link list: my facts only', async () => {
    const { svc } = build();
    expect(await svc.getFactlinks({ nSesid: SES } as any, { ownOnly: true, callerId: ME })).toEqual([FACTLINKS[0]]);
  });

  it('a failed look-up answers nothing (fail closed)', async () => {
    const { svc } = build('fail');
    expect(await svc.getFactByCompany({ nSesid: SES } as any, { ownOnly: true, callerId: ME })).toEqual([[BY_COMPANY[0][0]], [], []]);
    expect(await svc.getCompanylist({ nSesid: SES } as any, { ownOnly: true, callerId: ME })).toEqual([]);
    expect(await svc.getFactlinks({ nSesid: SES } as any, { ownOnly: true, callerId: ME })).toEqual([]);
  });
});
