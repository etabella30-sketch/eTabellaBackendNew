/**
 * The case-membership port. The rule itself (the SQL on the cloud, the `caseScope` list on the box) is an adapter;
 * shared code only asks "may this caller reach this case?" and gets a DomainError('forbidden') when not. Platform
 * admins are the adapter's decision too: the guard never exempts anyone itself.
 */
import type { Caller } from './caller';

export const CASE_ACCESS = 'ET_CASE_ACCESS';

export interface CaseAccess {
  /** Resolves when the caller may reach the case; throws DomainError('forbidden') otherwise. */
  assertMember(caller: Caller, nCaseid: string): Promise<void>;
}

/**
 * Task 24 fix round 1 (C1): the access limit's release switch (CASE_ACCESS_ENFORCE on the cloud), for shared code that
 * may not read the environment itself. Optional: a host that binds nothing leaves the decision to the consumer (the
 * comment fan-out treats "not bound" as on, so comment text fails closed).
 */
export const CASE_ACCESS_SWITCH = 'ET_CASE_ACCESS_SWITCH';

export interface CaseAccessSwitch {
  /** True while the access limit (dAccessEnd) is enforced; read per call. */
  enforced(): boolean;
}
