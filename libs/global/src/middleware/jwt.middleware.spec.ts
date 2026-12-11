import * as jwt from 'jsonwebtoken';
import { createHash } from 'crypto';
import { Logger } from '@nestjs/common';
import { CALLER_KEY } from '@app/api-kernel';
import { ACCOUNT_STATUS_SQL, ACCOUNT_STATUS_TTL_SECONDS, JwtMiddleware, accountStatusKey } from './jwt.middleware';

const SECRET = 'unit-test-secret';
const VICTIM = '44444444-4444-4444-8444-444444444444';
const BROWSER = 'browser-1';

describe('JwtMiddleware', () => {
    let rds: { getValue: jest.Mock; deleteValue: jest.Mock; deleteExpiredBoundSession: jest.Mock; setValueEx: jest.Mock; invalidateDraftRecoveryAndEndSession: jest.Mock };
    let db: { executeRef: jest.Mock; rowQuery: jest.Mock };
    let middleware: JwtMiddleware;
    let res: any;
    let next: jest.Mock;
    let session: any;
    let statusCache: Map<string, string>;

    const request = (token: string, method = 'POST') =>
        ({ method, originalUrl: '/x', headers: { authorization: `Bearer ${token}` }, body: {}, query: {} } as any);
    const past = () => Math.floor(Date.now() / 1000) - 60;

    beforeEach(() => {
        jest.spyOn(console, 'log').mockImplementation(() => undefined);
        session = { id: BROWSER, a: false };
        statusCache = new Map();
        rds = {
            getValue: jest.fn(async (key: string) => {
                if (key === `user/${VICTIM}`) return session === null ? null : JSON.stringify(session);
                return statusCache.get(key) ?? null;
            }),
            deleteValue: jest.fn(), deleteExpiredBoundSession: jest.fn().mockResolvedValue(false),
            setValueEx: jest.fn(async (key: string, value: string) => { statusCache.set(key, value); }),
            invalidateDraftRecoveryAndEndSession: jest.fn().mockResolvedValue(true),
        };
        db = {
            executeRef: jest.fn().mockResolvedValue({ success: true }),
            rowQuery: jest.fn().mockResolvedValue({ success: true, data: [{ cStatus: 'A', isAdmin: false }] }),
        };
        const config = { get: (key: string) => (key === 'JWT_SECRET' ? SECRET : 'origin') };
        middleware = new JwtMiddleware(rds as any, config as any, db as any);
        res = { status: jest.fn().mockReturnThis(), json: jest.fn().mockReturnThis() };
        next = jest.fn();
    });

    afterEach(() => jest.restoreAllMocks());

    it('accepts a valid token bound to the browser and injects identity', async () => {
        const req = request(jwt.sign({ userId: VICTIM, broweserId: BROWSER }, SECRET));
        await middleware.use(req, res, next);
        expect(next).toHaveBeenCalled();
        expect(req.body.nMasterid).toBe(VICTIM);
        expect(req.isAdmin).toBe(false);
        expect(req.verifiedBrowserId).toBe(BROWSER);
        expect(req.verifiedTokenHash).toBe(createHash('sha256').update(req.headers.authorization.split(' ')[1]).digest('hex'));
    });

    it('injects the verified identity for a bodyless DELETE', async () => {
        const req = request(jwt.sign({ userId: VICTIM, broweserId: BROWSER }, SECRET), 'DELETE');
        req.body = undefined;
        await middleware.use(req, res, next);
        expect(next).toHaveBeenCalled();
        expect(req.body.nMasterid).toBe(VICTIM);
        expect(req.verifiedBrowserId).toBe(BROWSER);
    });

    it('rejects a valid token whose browser binding is gone, without deleting anything', async () => {
        rds.getValue.mockResolvedValue(null);
        await middleware.use(request(jwt.sign({ userId: VICTIM, broweserId: BROWSER }, SECRET)), res, next);
        expect(res.status).toHaveBeenCalledWith(401);
        expect(next).not.toHaveBeenCalled();
        expect(rds.deleteValue).not.toHaveBeenCalled();
    });

    it("does not end another user's session for a token signed with the wrong key", async () => {
        await middleware.use(request(jwt.sign({ userId: VICTIM, broweserId: 'x' }, 'not-the-secret')), res, next);
        expect(res.status).toHaveBeenCalledWith(401);
        expect(rds.deleteValue).not.toHaveBeenCalled();
    });

    it('does not end a session for an expired token with a bad signature', async () => {
        const forged = jwt.sign({ userId: VICTIM, broweserId: 'x', exp: past() }, 'not-the-secret');
        await middleware.use(request(forged), res, next);
        expect(res.status).toHaveBeenCalledWith(401);
        expect(rds.deleteValue).not.toHaveBeenCalled();
    });

    it('does not end a session for an unsigned (alg none) token', async () => {
        const unsigned = jwt.sign({ userId: VICTIM, broweserId: 'x' }, '', { algorithm: 'none' } as any);
        await middleware.use(request(unsigned), res, next);
        expect(res.status).toHaveBeenCalledWith(401);
        expect(rds.deleteValue).not.toHaveBeenCalled();
    });

    it('ignores a malformed token', async () => {
        await middleware.use(request('not.a.jwt'), res, next);
        expect(res.status).toHaveBeenCalledWith(401);
        expect(rds.deleteValue).not.toHaveBeenCalled();
    });

    it('asks Redis to conditionally end only the exact correctly signed expired token', async () => {
        const expired = jwt.sign({ userId: VICTIM, broweserId: BROWSER, exp: past() }, SECRET);
        await middleware.use(request(expired), res, next);
        expect(res.status).toHaveBeenCalledWith(401);
        expect(db.executeRef).toHaveBeenCalledWith('log_insert', expect.objectContaining({ nMasterid: VICTIM }));
        expect(rds.deleteExpiredBoundSession).toHaveBeenCalledWith(VICTIM, BROWSER, createHash('sha256').update(expired).digest('hex'));
    });

    it('does not end the live session for a correctly signed, expired token from a replaced browser', async () => {
        // Signed in on browser-old, then on BROWSER: Redis now binds VICTIM to BROWSER.
        const stale = jwt.sign({ userId: VICTIM, broweserId: 'browser-old', exp: past() }, SECRET);
        await middleware.use(request(stale), res, next);
        expect(res.status).toHaveBeenCalledWith(401);
        expect(next).not.toHaveBeenCalled();
        expect(db.executeRef).toHaveBeenCalledWith('log_insert', expect.objectContaining({ nMasterid: VICTIM }));
        expect(rds.deleteExpiredBoundSession).toHaveBeenCalledWith(VICTIM, 'browser-old', createHash('sha256').update(stale).digest('hex'));
        expect(rds.deleteValue).not.toHaveBeenCalled();
    });

    it('does not delete anything for a correctly signed, expired token when no session is stored', async () => {
        rds.getValue.mockResolvedValue(null);
        await middleware.use(request(jwt.sign({ userId: VICTIM, broweserId: BROWSER, exp: past() }, SECRET)), res, next);
        expect(res.status).toHaveBeenCalledWith(401);
        expect(rds.deleteValue).not.toHaveBeenCalled();
    });

    it('handles a failing Redis delete in the request instead of leaving an unhandled rejection', async () => {
        rds.deleteExpiredBoundSession.mockRejectedValue(new Error('redis down'));
        const expired = jwt.sign({ userId: VICTIM, broweserId: BROWSER, exp: past() }, SECRET);
        await middleware.use(request(expired), res, next);
        expect(res.status).toHaveBeenCalledWith(401);
        expect(rds.deleteExpiredBoundSession).toHaveBeenCalled();
        expect(console.log).toHaveBeenCalledWith(expect.stringContaining('redis down'));
    });

    it('does not delete for a correctly signed, expired token that carries no browser id', async () => {
        rds.getValue.mockResolvedValue(JSON.stringify({ a: false }));
        await middleware.use(request(jwt.sign({ userId: VICTIM, exp: past() }, SECRET)), res, next);
        expect(res.status).toHaveBeenCalledWith(401);
        expect(rds.deleteValue).not.toHaveBeenCalled();
    });

    describe('account status (G2: disabled accounts and lost admin rights take effect at once)', () => {
        const KEY = accountStatusKey(VICTIM);
        const valid = () => jwt.sign({ userId: VICTIM, broweserId: BROWSER }, SECRET);
        const account = (cStatus: string, isAdmin: boolean) => ({ success: true, data: [{ cStatus, isAdmin }] });
        let warn: jest.SpyInstance;

        beforeEach(() => {
            warn = jest.spyOn(Logger.prototype, 'warn').mockImplementation(() => undefined);
        });

        it('reads the account by the token user with one read-only query and caches it for 60 s under its own key', async () => {
            const req = request(valid());
            await middleware.use(req, res, next);
            expect(next).toHaveBeenCalled();
            expect(db.rowQuery).toHaveBeenCalledTimes(1);
            expect(db.rowQuery).toHaveBeenCalledWith(ACCOUNT_STATUS_SQL, [VICTIM]);
            expect(ACCOUNT_STATUS_SQL).toMatch(/^SELECT /);
            expect(ACCOUNT_STATUS_SQL).toContain('"UserMaster"');
            expect(KEY).toBe(`ustatus/${VICTIM}`);
            expect(ACCOUNT_STATUS_TTL_SECONDS).toBe(60);
            expect(rds.setValueEx).toHaveBeenCalledWith(KEY, JSON.stringify({ s: 'A', a: false }), 60);
        });

        it('lets an active account through', async () => {
            const req = request(valid());
            await middleware.use(req, res, next);
            expect(next).toHaveBeenCalledTimes(1);
            expect(res.status).not.toHaveBeenCalled();
            expect(rds.invalidateDraftRecoveryAndEndSession).not.toHaveBeenCalled();
        });

        it('refuses a disabled account with 401, ends its session and logs the refusal', async () => {
            db.rowQuery.mockResolvedValue(account('I', false));
            const token = valid();
            const req = request(token);
            await middleware.use(req, res, next);
            expect(res.status).toHaveBeenCalledWith(401);
            expect(res.json).toHaveBeenCalledWith({ message: 'Account disabled' });
            expect(next).not.toHaveBeenCalled();
            expect(rds.invalidateDraftRecoveryAndEndSession).toHaveBeenCalledWith(VICTIM, BROWSER, createHash('sha256').update(token).digest('hex'));
            expect(db.executeRef).toHaveBeenCalledWith('log_insert', expect.objectContaining({ nMasterid: VICTIM, cRemark: 'Account disabled' }));
            expect(req[CALLER_KEY]).toBeUndefined();
        });

        it('refuses a disabled admin: the admin flag does not save it', async () => {
            session = { id: BROWSER, a: true };
            db.rowQuery.mockResolvedValue(account('I', true));
            await middleware.use(request(valid()), res, next);
            expect(res.status).toHaveBeenCalledWith(401);
            expect(next).not.toHaveBeenCalled();
        });

        it('refuses a token whose user has no UserMaster row', async () => {
            db.rowQuery.mockResolvedValue({ success: true, data: [] });
            await middleware.use(request(valid()), res, next);
            expect(res.status).toHaveBeenCalledWith(401);
            expect(res.json).toHaveBeenCalledWith({ message: 'Account disabled' });
            expect(next).not.toHaveBeenCalled();
            expect(rds.invalidateDraftRecoveryAndEndSession).toHaveBeenCalled();
        });

        it('still answers 401 Account disabled when ending the session or logging fails', async () => {
            db.rowQuery.mockResolvedValue(account('I', false));
            rds.invalidateDraftRecoveryAndEndSession.mockRejectedValue(new Error('redis down'));
            db.executeRef.mockRejectedValue(new Error('db down'));
            await middleware.use(request(valid()), res, next);
            expect(res.status).toHaveBeenCalledWith(401);
            expect(res.json).toHaveBeenCalledWith({ message: 'Account disabled' });
            expect(next).not.toHaveBeenCalled();
        });

        it('takes the admin flag from the database: admin in DB, not in the session -> admin', async () => {
            session = { id: BROWSER, a: false };
            db.rowQuery.mockResolvedValue(account('A', true));
            const req = request(valid());
            await middleware.use(req, res, next);
            expect(next).toHaveBeenCalled();
            expect(req.isAdmin).toBe(true);
            expect(req[CALLER_KEY]).toEqual({ userId: VICTIM, family: 'cloud-jwt', isPlatformAdmin: true, caseScope: 'membership' });
        });

        it('takes the admin flag from the database: admin in the session, not in DB -> not admin', async () => {
            session = { id: BROWSER, a: true };
            db.rowQuery.mockResolvedValue(account('A', false));
            const req = request(valid());
            await middleware.use(req, res, next);
            expect(next).toHaveBeenCalled();
            expect(req.isAdmin).toBe(false);
            expect(req[CALLER_KEY].isPlatformAdmin).toBe(false);
        });

        it('uses a cached value without querying the database', async () => {
            statusCache.set(KEY, JSON.stringify({ s: 'A', a: true }));
            const req = request(valid());
            await middleware.use(req, res, next);
            expect(db.rowQuery).not.toHaveBeenCalled();
            expect(rds.setValueEx).not.toHaveBeenCalled();
            expect(req.isAdmin).toBe(true);
            expect(next).toHaveBeenCalled();
        });

        it('refuses from a cached disabled value without querying the database', async () => {
            statusCache.set(KEY, JSON.stringify({ s: 'I', a: false }));
            await middleware.use(request(valid()), res, next);
            expect(db.rowQuery).not.toHaveBeenCalled();
            expect(res.status).toHaveBeenCalledWith(401);
            expect(next).not.toHaveBeenCalled();
        });

        it('reads the database again once the cached value has expired', async () => {
            await middleware.use(request(valid()), res, next);
            await middleware.use(request(valid()), res, next);
            expect(db.rowQuery).toHaveBeenCalledTimes(1);
            statusCache.delete(KEY); // Redis dropped the key after its 60 s TTL
            db.rowQuery.mockResolvedValue(account('I', false));
            await middleware.use(request(valid()), res, next);
            expect(db.rowQuery).toHaveBeenCalledTimes(2);
            expect(res.status).toHaveBeenCalledWith(401);
            expect(next).toHaveBeenCalledTimes(2);
        });

        it('ignores a malformed cached value and reads the database', async () => {
            statusCache.set(KEY, '{"s":1}');
            await middleware.use(request(valid()), res, next);
            expect(db.rowQuery).toHaveBeenCalledTimes(1);
            expect(next).toHaveBeenCalled();
        });

        it('DB error and no cached value: continues with the session flag, logs a warning, caches nothing', async () => {
            session = { id: BROWSER, a: true };
            db.rowQuery.mockResolvedValue({ success: false, error: 'connection refused' });
            const req = request(valid());
            await middleware.use(req, res, next);
            expect(next).toHaveBeenCalled();
            expect(res.status).not.toHaveBeenCalled();
            expect(req.isAdmin).toBe(true);
            expect(req[CALLER_KEY].isPlatformAdmin).toBe(true);
            expect(warn).toHaveBeenCalledWith(expect.stringContaining(VICTIM));
            expect(rds.setValueEx).not.toHaveBeenCalled();
        });

        it('DB throws and no cached value: same fallback', async () => {
            db.rowQuery.mockRejectedValue(new Error('boom'));
            const req = request(valid());
            await middleware.use(req, res, next);
            expect(next).toHaveBeenCalled();
            expect(req.isAdmin).toBe(false);
            expect(warn).toHaveBeenCalled();
            expect(rds.setValueEx).not.toHaveBeenCalled();
        });

        it('DB timeout and no cached value: same fallback, nothing cached', async () => {
            jest.useFakeTimers();
            try {
                db.rowQuery.mockReturnValue(new Promise(() => undefined));
                const req = request(valid());
                const done = middleware.use(req, res, next);
                await jest.advanceTimersByTimeAsync(10_000);
                await done;
                expect(next).toHaveBeenCalled();
                expect(warn).toHaveBeenCalled();
                expect(rds.setValueEx).not.toHaveBeenCalled();
            } finally {
                jest.useRealTimers();
            }
        });

        it('DB error with a cached value: the cached value is used, not the session flag', async () => {
            session = { id: BROWSER, a: true };
            statusCache.set(KEY, JSON.stringify({ s: 'A', a: false }));
            db.rowQuery.mockRejectedValue(new Error('boom'));
            const req = request(valid());
            await middleware.use(req, res, next);
            expect(next).toHaveBeenCalled();
            expect(req.isAdmin).toBe(false);
            expect(warn).not.toHaveBeenCalled();
        });

        it('Redis cache read fails: reads the database instead', async () => {
            rds.getValue.mockImplementation(async (key: string) => {
                if (key === `user/${VICTIM}`) return JSON.stringify(session);
                throw new Error('redis down');
            });
            db.rowQuery.mockResolvedValue(account('I', false));
            await middleware.use(request(valid()), res, next);
            expect(db.rowQuery).toHaveBeenCalled();
            expect(res.status).toHaveBeenCalledWith(401);
        });

        it('a failing cache write does not block an active user', async () => {
            rds.setValueEx.mockRejectedValue(new Error('redis down'));
            await middleware.use(request(valid()), res, next);
            expect(next).toHaveBeenCalled();
        });

        it('checks the account only after the token and session binding: a stale browser never reaches it', async () => {
            session = { id: 'another-browser', a: false };
            await middleware.use(request(valid()), res, next);
            expect(res.json).toHaveBeenCalledWith({ message: 'Old Token' });
            expect(db.rowQuery).not.toHaveBeenCalled();
        });
    });
});
