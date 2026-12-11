import {
  CallHandler,
  ExecutionContext,
  ForbiddenException,
  Global,
  HttpException,
  Inject,
  Injectable,
  Logger,
  Module,
  Optional,
  NestInterceptor,
  ServiceUnavailableException,
} from '@nestjs/common';
import { catchError, defer, mergeMap, Observable, of } from 'rxjs';
import {
  CASE_ACCESS_CHECK_UNAVAILABLE_CODE,
  CASE_ACCESS_ENDED_CODE,
  CASE_ACCESS_ENDED_MESSAGE,
  CASE_ACCESS_REVOKED_CODE,
  CASE_ACCESS_REVOKED_MESSAGE,
  caseAccessAssignmentRouteOf,
  caseAccessSessionRouteOf,
} from '@app/permissions';
import { CaseAccessCheckOptions, CaseAccessGateService, CaseAccessVerdict } from './case-access-gate';

/** Environment switch: the access LIMIT is enforced only when this is exactly 'true'; membership (Task 30) always is. */
export const CASE_ACCESS_ENFORCE_ENV = 'CASE_ACCESS_ENFORCE';

/** The release switch: true only for the exact text 'true'. The interceptor and the download / export / upload helpers share it. */
export function isCaseAccessEnforced(): boolean {
  return process.env[CASE_ACCESS_ENFORCE_ENV] === 'true';
}

/** Task 31 fix round 1 (I2): the request key the interceptor sets when the gate passed a case only through an assignment. */
export const CASE_ACCESS_ASSIGNED_ONLY = 'etCaseAccessAssignedOnly';

/**
 * Whether the caller reached this request's case only through a session assignment (no active team row): the route
 * must then serve the caller's own rows only (B2 owner + assignment), never rows that were merely shared with them.
 */
export function caseAccessAssignedOnly(req: unknown): boolean {
  return !!req && typeof req === 'object' && (req as Record<string, unknown>)[CASE_ACCESS_ASSIGNED_ONLY] === true;
}

/** The refusal a verdict stands for (403 ended or revoked, 503 unavailable), or null for a pass. Shared by the interceptor and the helpers. */
export function caseAccessException(verdict: CaseAccessVerdict): HttpException | null {
  // Task 31: a person with no team row gets the same body as an inactive one (the FE already reads that code).
  if (verdict.kind === 'revoked' || verdict.kind === 'no_access') {
    return new ForbiddenException({
      message: CASE_ACCESS_REVOKED_MESSAGE,
      cCode: CASE_ACCESS_REVOKED_CODE,
      nCaseid: verdict.nCaseid,
    });
  }
  if (verdict.kind === 'ended') {
    return new ForbiddenException({
      message: CASE_ACCESS_ENDED_MESSAGE,
      cCode: CASE_ACCESS_ENDED_CODE,
      nCaseid: verdict.nCaseid,
    });
  }
  if (verdict.kind === 'unavailable') {
    return new ServiceUnavailableException({
      message: 'Access check unavailable.',
      cCode: CASE_ACCESS_CHECK_UNAVAILABLE_CODE,
    });
  }
  return null;
}

/**
 * Route patterns the interceptor never checks, matched by anchored prefix on static segments. Sign-in is not here: it
 * lives in an app that does not get this interceptor, and a request without a caller is never checked anyway.
 */
export const CASE_ACCESS_EXEMPT_PATHS: readonly string[] = [
  '/permission/enforcement',
  '/admin-dashboard',
  '/user-dashboard/endedcases',
];

export interface CaseAccessInterceptorOptions {
  /** Leading global-prefix segments to skip before matching an exemption. None of today's apps set one. */
  routePrefix?: readonly string[];
  /** The release switch, read once per request. */
  enforced?: () => boolean;
}
export const CASE_ACCESS_OPTIONS = 'CASE_ACCESS_OPTIONS';

const segments = (path: string): string[] => path.toLowerCase().split('/').filter(Boolean);
const EXEMPT_SEGMENTS = CASE_ACCESS_EXEMPT_PATHS.map(segments);
const isStatic = (segment: string): boolean => !segment.startsWith(':') && !/[*(]/.test(segment);

/**
 * True when the ROUTE PATTERN (never the client's URL) starts with an exempt sequence of static segments. A pattern
 * segment that is a parameter or wildcard never matches, so a client cannot choose its way into an exemption.
 */
export function isCaseAccessExempt(pattern: unknown, routePrefix: readonly string[] = []): boolean {
  if (typeof pattern !== 'string' || !pattern) return false;
  let have = segments(pattern);
  const prefix = routePrefix.map(p => p.toLowerCase());
  if (prefix.length && prefix.every((p, i) => have[i] === p)) have = have.slice(prefix.length);
  return EXEMPT_SEGMENTS.some(want =>
    want.length > 0 && have.length >= want.length && want.every((seg, i) => have[i] === seg && isStatic(have[i])));
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

@Injectable()
export class CaseAccessInterceptor implements NestInterceptor {
  private readonly logger = new Logger('CaseAccessInterceptor');
  private readonly enforced: () => boolean;
  private readonly routePrefix: readonly string[];

  constructor(
    private readonly gate: CaseAccessGateService,
    @Optional() @Inject(CASE_ACCESS_OPTIONS) options?: CaseAccessInterceptorOptions,
  ) {
    this.enforced = options?.enforced ?? isCaseAccessEnforced;
    this.routePrefix = options?.routePrefix ?? [];
  }

  intercept(context: ExecutionContext, next: CallHandler): Observable<any> {
    if (context.getType() !== 'http') return next.handle();
    // Task 30 R1: with the switch off the gate still runs, for membership only (an inactive team row is no access);
    // the access limit waits for the switch.
    const limit = this.enforced();
    const req = context.switchToHttp().getRequest();
    if (!req) return next.handle();
    const pattern = req.route?.path;
    if (isCaseAccessExempt(pattern, this.routePrefix)) return next.handle();

    // Every family that carries a person's id is checked (cloud-jwt and edge-online both do).
    const caller = req.etCaller;
    if (!caller || typeof caller.userId !== 'string' || !UUID_RE.test(caller.userId)) return next.handle();
    const userId: string = caller.userId;
    const isAdmin = req.isAdmin === true || caller.isPlatformAdmin === true;

    // Task 31 (review C2): a person with no active team row is refused (no_access) unless the route lets an assignment
    // through (@CaseAccessSessionRoute) or its own rule decides (@CaseAccessAssignmentRoute, below).
    const handler = context.getHandler?.();
    const sessionRoute = caseAccessSessionRouteOf(handler);
    const options: CaseAccessCheckOptions = {
      noAccess: true,
      ...(limit ? {} : { limit: false }),
      ...(sessionRoute ? { assignment: sessionRoute.scope } : {}),
    };
    const verdict$ = defer(() => this.gate.check({ userId, isAdmin }, [req.query, req.body], options)).pipe(
      catchError(error => {
        this.logger.warn(`case access check failed: ${(error as Error)?.message ?? 'error'}`);
        return of({ kind: 'unavailable' } as CaseAccessVerdict);
      }),
    );
    return verdict$.pipe(
      mergeMap(raw => {
        // An ended answer never refuses while the switch is off, whatever the gate said.
        const verdict: CaseAccessVerdict = !limit && raw.kind === 'ended' ? { kind: 'pass' } : raw;
        // Task 30 fix round 1 (C1): on a route of the assignment allow-list (@CaseAccessAssignmentRoute) a person whose
        // rows in the case are all inactive gets what a person with no row gets: the route's own rule decides.
        if ((verdict.kind === 'revoked' || verdict.kind === 'no_access') && caseAccessAssignmentRouteOf(handler)) return next.handle();
        // Task 31: a venue box edge token keeps today's answer for a person with no row (CaseScopeGuard checks its cases
        // against the token: an active row or a session assignment); revoked is refused as before.
        if (verdict.kind === 'no_access' && caller.family === 'edge-online') return next.handle();
        if (verdict.kind === 'no_access') {
          this.logger.warn(`case access refused (no active team row): user=${userId} case=${verdict.nCaseid} route=${typeof pattern === 'string' ? pattern : '-'}`);
        }
        if (verdict.kind === 'revoked') {
          this.logger.warn(`case access revoked (inactive team row): user=${userId} case=${verdict.nCaseid} route=${typeof pattern === 'string' ? pattern : '-'}`);
        }
        if (verdict.kind === 'ended') {
          this.logger.warn(`case access ended: user=${userId} case=${verdict.nCaseid} route=${typeof pattern === 'string' ? pattern : '-'}`);
        }
        const refusal = caseAccessException(verdict);
        if (refusal) throw refusal;
        if (verdict.kind === 'pass' && verdict.assigned === true) req[CASE_ACCESS_ASSIGNED_ONLY] = true;
        return next.handle();
      }),
    );
  }
}

@Global()
@Module({ providers: [CaseAccessGateService], exports: [CaseAccessGateService] })
export class CaseAccessModule {}
