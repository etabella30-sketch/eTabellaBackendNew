import { Injectable, Logger, NestMiddleware } from '@nestjs/common';
import { Request, Response, NextFunction } from 'express';
import * as jwt from 'jsonwebtoken';
import { RedisDbService } from '../db/redis-db/redis-db.service';
import { ConfigService } from '@nestjs/config';
import { DbService } from '../db/pg/db.service';
import { CALLER_KEY, type Caller } from '@app/api-kernel';
import { createHash } from 'crypto';

/** $1 = nUserid. The caller's account status and platform-admin flag, read on every sign-in check (cached, see below). */
export const ACCOUNT_STATUS_SQL = `SELECT u."cStatus", u."isAdmin" FROM "UserMaster" u WHERE u."nUserid" = $1::uuid`;
/** How long a successful account read is cached in Redis: a disabled account or a removed admin takes effect within this. */
export const ACCOUNT_STATUS_TTL_SECONDS = 60;
/** Redis key of the cached account read, JSON `{ s: cStatus | null (no row), a: isAdmin }`. */
export const accountStatusKey = (userId: string): string => `ustatus/${userId}`;
/** A database read slower than this counts as failed (fallback below). */
export const ACCOUNT_STATUS_TIMEOUT_MS = 3000;

interface AccountStatus { s: string | null; a: boolean }

/** A cached account value, or null when absent or not of the expected shape (then the database is read). */
function parseAccountStatus(raw: unknown): AccountStatus | null {
  if (typeof raw !== 'string') return null;
  try {
    const v = JSON.parse(raw);
    if (v && typeof v === 'object' && (typeof v.s === 'string' || v.s === null) && typeof v.a === 'boolean') return { s: v.s, a: v.a };
  } catch {
    /* malformed: read the database */
  }
  return null;
}

@Injectable()
export class JwtMiddleware implements NestMiddleware {
  private readonly logger = new Logger('JwtMiddleware');
  constructor(private rds: RedisDbService, private config: ConfigService,
    private db: DbService
  ) {
  }
  async use(req: Request, res: Response, next: NextFunction) {
    console.log(`[JWT-MW] ===== REQUEST ${req.method} ${req.originalUrl} =====`);
    const token = req.headers.authorization?.split(' ')[1] || req.cookies?.access_token;

    if (!token) {
      return res.status(403).json({ message: 'A token is required for authentication' });
    }
    let decoded: any
    try {
      decoded = jwt.verify(token, this.config.get('JWT_SECRET'));
      // req['nMasterid'] = decoded;
      if (req.method === 'POST' || req.method === 'PUT' || req.method === 'DELETE') {
        // Bodyless DELETEs (including recovery-key cleanup) still need the
        // server-derived caller identity; Express may leave req.body unset.
        if (req.body == null) req.body = {};
        req.body.nMasterid = decoded.userId;
      } else if (req.method === 'GET') {
        req.query.nMasterid = decoded.userId;
      }

    } catch (err) {
      // Only a correctly signed token may end its user's Redis session; the payload of an
      // unverified (possibly forged) token could name any user.
      const signed = this.verifiedPayload(token);
      if (err && err.name == 'TokenExpiredError') {
        try {
          let origin = this.config.get('ORIGIN');
          let jOther = { O: origin };
          decoded = jwt.decode(token);
          let mdl = {
            "nLCatid": 4, "nMasterid": decoded.userId, cRemark: `${err?.message} at ${err?.expiredAt}`, "cType": 'O',
            "jData": jOther
          }
          await this.db.executeRef('log_insert', mdl);
          await this.endBoundSession(signed, token);
        } catch (error) {
          console.log(`User logout ${error}`);
        }
      } else {
        try {
          let origin = this.config.get('ORIGIN');
          let jOther = { O: origin };
          decoded = jwt.decode(token);
          let log_data = { "nLCatid": 4, "nMasterid": decoded.userId, cRemark: err && err.message ? err.message : `${JSON.stringify(err).substring(0, 200)}`, "cType": 'O', "jData": jOther }
          await this.db.executeRef('log_insert', log_data);
          await this.endBoundSession(signed, token);
        } catch (error) {
          console.log(`User logout ${error}`);
          // this.logservice.info(`User logout ${error}`, this.logApp)
        }
      }
      return res.status(401).json({ message: 'Invalid Token' });
    }

    try {
      let dataUSR = await this.rds.getValue(`user/${decoded.userId}`);
      let objs = JSON.parse(dataUSR);
      if (objs.id != decoded.broweserId) {
        console.log(`[JWT-MW] BrowserId mismatch for user ${decoded.userId} — token: ${decoded.broweserId}, redis: ${objs.id}`);
        let origin = this.config.get('ORIGIN');
        let jOther = { O: origin };
        let log_data = { "nLCatid": 3, "nMasterid": decoded.userId, cRemark: 'Browser id not Match', "cType": 'O', "jData": jOther }
        await this.db.executeRef('log_insert', log_data);
        return res.status(401).json({ message: 'Old Token' });
      }
      const tokenHash = createHash('sha256').update(token).digest('hex');
      // G2: the account as the database has it now (cached up to ACCOUNT_STATUS_TTL_SECONDS); null = unreadable.
      const account = await this.accountStatus(decoded.userId);
      if (account && account.s !== 'A') {
        await this.refuseDisabled(decoded.userId, String(decoded.broweserId), tokenHash);
        return res.status(401).json({ message: 'Account disabled' });
      }
      // Admin from the database; the session's flag only when the account could not be read (owner fallback).
      const isAdmin = account ? account.a === true : !!objs.a;
      // Attach isAdmin directly to the request object
      req['isAdmin'] = isAdmin;
      // Set only after JWT verification and Redis session binding. Recovery and
      // signout use this value to avoid operating on a replacement session.
      req['verifiedBrowserId'] = String(decoded.broweserId);
      req['verifiedTokenHash'] = tokenHash;
      req[CALLER_KEY] = { userId: decoded.userId, family: 'cloud-jwt', isPlatformAdmin: isAdmin, caseScope: 'membership' } satisfies Caller;

    } catch (error) {
      return res.status(401).json({ message: 'Old Token' });
    }
    next();
  }

  /**
   * Ends the Redis session a failing (but correctly signed) token belongs to - only while
   * Redis still binds the user to that token's browser. A stale token from a browser the
   * user has since replaced (signed in elsewhere) must not log out the live session.
   * Same binding test as the check below and authapi isSessionBound.
   */
  private async endBoundSession(signed: any, token: string): Promise<void> {
    if (!signed?.userId || signed.broweserId == null) return;
    // Legacy sessions without a token hash remain intact; their expired JWTs
    // are still rejected. A hashed session is deleted only if this exact token
    // is still current, atomically with respect to a concurrent re-login.
    const hash = createHash('sha256').update(token).digest('hex');
    await this.rds.deleteExpiredBoundSession(signed.userId, String(signed.broweserId), hash);
  }

  /**
   * The caller's account `{ s: cStatus (null = no UserMaster row), a: isAdmin }`: from the Redis cache, else one
   * read-only query (cached for ACCOUNT_STATUS_TTL_SECONDS). Null when it cannot be read (DB error or timeout) and
   * nothing is cached; a failed read is never cached. Never throws.
   */
  private async accountStatus(userId: string): Promise<AccountStatus | null> {
    const key = accountStatusKey(userId);
    try {
      const cached = parseAccountStatus(await this.rds.getValue(key));
      if (cached) return cached;
    } catch (error) {
      this.logger.warn(`account status cache read failed for ${userId}: ${(error as Error)?.message ?? error}`);
    }

    let fresh: AccountStatus | null = null;
    let timer: NodeJS.Timeout | undefined;
    try {
      const timeout = new Promise<'timeout'>((resolve) => { timer = setTimeout(() => resolve('timeout'), ACCOUNT_STATUS_TIMEOUT_MS); });
      const res: any = await Promise.race([this.db.rowQuery(ACCOUNT_STATUS_SQL, [userId]), timeout]);
      if (res === 'timeout') {
        this.logger.warn(`account status read timed out for ${userId}; using the session's admin flag`);
      } else if (!res?.success || !Array.isArray(res.data)) {
        this.logger.warn(`account status read failed for ${userId}: ${res?.error ?? 'no result'}; using the session's admin flag`);
      } else {
        const row = res.data[0];
        fresh = row ? { s: typeof row.cStatus === 'string' ? row.cStatus : null, a: row.isAdmin === true } : { s: null, a: false };
      }
    } catch (error) {
      this.logger.warn(`account status read failed for ${userId}: ${(error as Error)?.message ?? error}; using the session's admin flag`);
    } finally {
      if (timer) clearTimeout(timer);
    }
    if (!fresh) return null;

    try {
      await this.rds.setValueEx(key, JSON.stringify(fresh), ACCOUNT_STATUS_TTL_SECONDS);
    } catch (error) {
      this.logger.warn(`account status cache write failed for ${userId}: ${(error as Error)?.message ?? error}`);
    }
    return fresh;
  }

  /** A disabled (or deleted) account: log the refusal and end its session the way sign-out does. Never throws. */
  private async refuseDisabled(userId: string, browserId: string, tokenHash: string): Promise<void> {
    try {
      const origin = this.config.get('ORIGIN');
      await this.db.executeRef('log_insert', { "nLCatid": 3, "nMasterid": userId, cRemark: 'Account disabled', "cType": 'O', "jData": { O: origin } });
    } catch (error) {
      console.log(`Account disabled log ${error}`);
    }
    try {
      await this.rds.invalidateDraftRecoveryAndEndSession(userId, browserId, tokenHash);
    } catch (error) {
      console.log(`Account disabled logout ${error}`);
    }
  }

  /** The token's payload when its signature is valid (expiry ignored), else null. */
  private verifiedPayload(token: string): any {
    try {
      return jwt.verify(token, this.config.get('JWT_SECRET'), { ignoreExpiration: true });
    } catch {
      return null;
    }
  }
}
