import {
  CallHandler,
  ExecutionContext,
  ForbiddenException,
  Global,
  Injectable,
  Module,
  NestInterceptor,
  ServiceUnavailableException,
} from '@nestjs/common';
import { from, mergeMap, Observable } from 'rxjs';
import {
  CASE_ACCESS_CHECK_UNAVAILABLE_CODE,
  CASE_ACCESS_ENDED_CODE,
  CASE_ACCESS_ENDED_MESSAGE,
} from '@app/permissions';
import { CaseAccessGateService } from './case-access-gate';

/** Path prefixes the interceptor never checks (matched as a segment sequence of the routed path). */
export const CASE_ACCESS_EXEMPT_PATHS: readonly string[] = [
  '/permission/enforcement',
  '/admin-dashboard/',
  '/user-dashboard/endedcases',
  '/auth/',
];

const segments = (path: string): string[] =>
  path.split(/[?#]/, 1)[0].toLowerCase().split('/').filter(Boolean);

const EXEMPT_SEGMENTS = CASE_ACCESS_EXEMPT_PATHS.map(segments);

/** True when the routed path equals, or contains, an exempt segment sequence. Never reads the raw URL. */
export function isCaseAccessExempt(path: unknown): boolean {
  if (typeof path !== 'string' || !path) return false;
  const have = segments(path);
  return EXEMPT_SEGMENTS.some(want =>
    want.length > 0 && have.some((_, i) => want.every((seg, j) => have[i + j] === seg)));
}

@Injectable()
export class CaseAccessInterceptor implements NestInterceptor {
  constructor(private readonly gate: CaseAccessGateService) {}

  intercept(context: ExecutionContext, next: CallHandler): Observable<any> {
    if (context.getType() !== 'http') return next.handle();
    const req = context.switchToHttp().getRequest();
    if (!req) return next.handle();
    if (isCaseAccessExempt(req.path) || isCaseAccessExempt(req.route?.path)) return next.handle();

    const caller = req.etCaller;
    if (!caller || caller.family !== 'cloud-jwt') return next.handle();
    const userId = typeof caller.userId === 'string' && caller.userId ? caller.userId : null;
    const isAdmin = req.isAdmin === true || caller.isPlatformAdmin === true;

    return from(this.gate.check({ userId, isAdmin }, [req.query, req.body])).pipe(
      mergeMap(verdict => {
        if (verdict.kind === 'ended') {
          throw new ForbiddenException({
            message: CASE_ACCESS_ENDED_MESSAGE,
            cCode: CASE_ACCESS_ENDED_CODE,
            nCaseid: verdict.nCaseid,
          });
        }
        if (verdict.kind === 'unavailable') {
          throw new ServiceUnavailableException({
            message: 'Access check unavailable.',
            cCode: CASE_ACCESS_CHECK_UNAVAILABLE_CODE,
          });
        }
        return next.handle();
      }),
    );
  }
}

@Global()
@Module({ providers: [CaseAccessGateService], exports: [CaseAccessGateService] })
export class CaseAccessModule {}
