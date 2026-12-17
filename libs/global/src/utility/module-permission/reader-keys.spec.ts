import {
    ACTIVE_MEMBER_SQL, READER, READER_DENIED, READER_FDW_KEYS, readerKeyRefusal, ReaderKeyDb, readerMemberKeyRefusal,
} from './reader-keys';

const CASE = '11111111-1111-4111-8111-111111111111';
const USER = '22222222-2222-4222-8222-222222222222';

function fakeDb(opts: { on?: Set<string>; denied?: string[]; enforced?: string[]; rowFails?: boolean; moduleFails?: boolean } = {}) {
    const on = opts.on ?? new Set(Object.values(READER));
    const db: ReaderKeyDb & { rowQuery: jest.Mock; executeRef: jest.Mock } = {
        rowQuery: jest.fn(async (_sql: string, params: unknown[]) => {
            if (opts.rowFails) return { success: false, error: 'boom' };
            return { success: true, data: [{ ok: on.has(String(params[2])) }] };
        }),
        executeRef: jest.fn(async () => {
            if (opts.moduleFails) return { success: false, error: 'boom' };
            return { success: true, data: [[{ jPermission: opts.denied ?? [], jEnforced: opts.enforced ?? [] }]] };
        }),
    };
    return db;
}

describe('reader-keys constants', () => {
    it('names the 35 Reader and analysis keys once each', () => {
        const keys = Object.values(READER);
        expect(keys).toHaveLength(35);
        expect(new Set(keys).size).toBe(35);
        keys.forEach((k) => expect(k.startsWith('reader.')).toBe(true));
    });

    it('has the front end\'s sentence for every key, word for word', () => {
        for (const k of Object.values(READER)) expect(READER_DENIED[k]).toMatch(/^You do not have permission to .+ in this case\.$/);
        expect(READER_DENIED[READER.CREATE_FACT]).toBe('You do not have permission to create Facts in this case.');
        expect(READER_DENIED[READER.DELETE_QFACT]).toBe('You do not have permission to delete QFacts in this case.');
        expect(READER_DENIED[READER.CHANGE_ISSUES_MANY]).toBe('You do not have permission to change issues on many QFacts at once in this case.');
        expect(READER_DENIED[READER.PUT_MARKS_IN_GROUP]).toBe('You do not have permission to put marks in a Private Analysis Group in this case.');
        expect(READER_DENIED[READER.OPEN_DOCUMENTS]).toBe('You do not have permission to open documents in the Reader in this case.');
    });

    it('FDW covers the Fact, QFact and DocLink writes only', () => {
        expect(READER_FDW_KEYS.has(READER.EDIT_FACT)).toBe(true);
        expect(READER_FDW_KEYS.has(READER.DELETE_DOCLINK)).toBe(true);
        expect(READER_FDW_KEYS.has(READER.OPEN_DOCLINK)).toBe(false);
        expect(READER_FDW_KEYS.has(READER.COMMENT)).toBe(false);
        expect(READER_FDW_KEYS.has(READER.CAPTURE_QFACT)).toBe(false);
    });
});

describe('readerKeyRefusal', () => {
    it('null when every key is on', async () => {
        const db = fakeDb();
        await expect(readerKeyRefusal(db, CASE, USER, [READER.CREATE_CLAIM, READER.EDIT_ISSUE])).resolves.toBeNull();
        expect(db.rowQuery).toHaveBeenCalledTimes(2);
        expect(db.rowQuery.mock.calls[0][1]).toEqual([CASE, USER, READER.CREATE_CLAIM]);
        expect(db.executeRef).not.toHaveBeenCalled();
    });

    it('403 with the key and its sentence for the first key that is off', async () => {
        const on = new Set<string>(Object.values(READER));
        on.delete(READER.EDIT_ISSUE);
        const r = await readerKeyRefusal(fakeDb({ on }), CASE, USER, [READER.CREATE_CLAIM, READER.EDIT_ISSUE]);
        expect(r).toEqual({
            status: 403,
            body: {
                msg: -1, value: READER_DENIED[READER.EDIT_ISSUE], message: READER_DENIED[READER.EDIT_ISSUE],
                cCode: 'permission_denied', cKey: READER.EDIT_ISSUE,
            },
        });
    });

    it('a Fact write also needs FDW by the switch rule: denied AND switched on refuses, denied alone does not', async () => {
        const blocked = await readerKeyRefusal(fakeDb({ denied: ['FDW'], enforced: ['FDW'] }), CASE, USER, [READER.EDIT_FACT]);
        expect(blocked?.status).toBe(403);
        expect(blocked?.body.cKey).toBe(READER.EDIT_FACT);
        await expect(readerKeyRefusal(fakeDb({ denied: ['FDW'], enforced: [] }), CASE, USER, [READER.EDIT_FACT])).resolves.toBeNull();
    });

    it('the old-code keys follow only the switch rule (D3 a): Capture QFact = FDW, Draw marks = AM', async () => {
        const off = new Set<string>();
        const db = fakeDb({ on: off });
        await expect(readerKeyRefusal(db, CASE, USER, [READER.CAPTURE_QFACT, READER.DRAW_MARKS])).resolves.toBeNull();
        expect(db.rowQuery).not.toHaveBeenCalled();
        const am = await readerKeyRefusal(fakeDb({ denied: ['AM'], enforced: ['AM'] }), CASE, USER, [READER.DRAW_MARKS]);
        expect(am?.body.cKey).toBe(READER.DRAW_MARKS);
        const fdw = await readerKeyRefusal(fakeDb({ denied: ['FDW'], enforced: ['FDW'] }), CASE, USER, [READER.CAPTURE_QFACT]);
        expect(fdw?.body.cKey).toBe(READER.CAPTURE_QFACT);
    });

    it('reads the old-code list once for several keys', async () => {
        const db = fakeDb();
        await readerKeyRefusal(db, CASE, USER, [READER.CAPTURE_QFACT, READER.EDIT_FACT, READER.DELETE_FACT]);
        expect(db.executeRef).toHaveBeenCalledTimes(1);
        expect(db.executeRef).toHaveBeenCalledWith('pm_get_user_permission', { nCaseid: CASE, nMasterid: USER });
    });

    it('503 "Try again" when a check cannot be read (fails closed)', async () => {
        await expect(readerKeyRefusal(fakeDb({ rowFails: true }), CASE, USER, [READER.CREATE_CLAIM]))
            .resolves.toEqual({ status: 503, body: { msg: -1, value: 'Try again', message: 'Your permissions could not be checked. Try again.' } });
        await expect(readerKeyRefusal(fakeDb({ moduleFails: true }), CASE, USER, [READER.CAPTURE_QFACT]))
            .resolves.toMatchObject({ status: 503 });
        const throws = fakeDb();
        throws.rowQuery.mockRejectedValueOnce(new Error('down'));
        await expect(readerKeyRefusal(throws, CASE, USER, [READER.CREATE_CLAIM])).resolves.toMatchObject({ status: 503 });
    });

    it('a missing or malformed case or user refuses the first key without a query', async () => {
        const db = fakeDb();
        const r = await readerKeyRefusal(db, 'not-a-uuid', USER, [READER.CREATE_CLAIM]);
        expect(r?.status).toBe(403);
        expect(r?.body.cKey).toBe(READER.CREATE_CLAIM);
        expect((await readerKeyRefusal(db, CASE, undefined, [READER.CREATE_CLAIM]))?.status).toBe(403);
        expect(db.rowQuery).not.toHaveBeenCalled();
    });

    it('no keys: nothing asked, null', async () => {
        const db = fakeDb();
        await expect(readerKeyRefusal(db, CASE, USER, [])).resolves.toBeNull();
        expect(db.rowQuery).not.toHaveBeenCalled();
    });
});

describe('readerMemberKeyRefusal (session assignees keep today\'s rule)', () => {
    function withMember(member: boolean | 'down', on = new Set<string>(Object.values(READER))) {
        const db = fakeDb({ on });
        const inner = db.rowQuery.getMockImplementation()!;
        db.rowQuery.mockImplementation(async (sql: string, params: unknown[]) => {
            if (sql === ACTIVE_MEMBER_SQL) return member === 'down' ? { success: false } : { success: true, data: [{ ok: member }] };
            return inner(sql, params);
        });
        return db;
    }

    it('an active member is checked', async () => {
        const off = new Set<string>(Object.values(READER));
        off.delete(READER.CREATE_FACT);
        const r = await readerMemberKeyRefusal(withMember(true, off), CASE, USER, [READER.CREATE_FACT]);
        expect(r?.body.cKey).toBe(READER.CREATE_FACT);
    });

    it('a person with no active row in the case (a session assignee) is left to today\'s rule', async () => {
        const db = withMember(false, new Set());
        await expect(readerMemberKeyRefusal(db, CASE, USER, [READER.CREATE_FACT])).resolves.toBeNull();
        expect(db.rowQuery).toHaveBeenCalledTimes(1);
    });

    it('membership that cannot be read refuses (503)', async () => {
        await expect(readerMemberKeyRefusal(withMember('down'), CASE, USER, [READER.CREATE_FACT])).resolves.toMatchObject({ status: 503 });
    });

    it('bad ids refuse without a query', async () => {
        const db = withMember(true);
        expect((await readerMemberKeyRefusal(db, 'x', USER, [READER.CREATE_FACT]))?.status).toBe(403);
        expect(db.rowQuery).not.toHaveBeenCalled();
    });
});
