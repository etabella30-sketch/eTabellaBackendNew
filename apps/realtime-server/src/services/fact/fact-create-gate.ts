import { ForbiddenException, InternalServerErrorException } from '@nestjs/common';
import { isDomainError } from '@app/api-kernel';
import { assertFactEditAllowed, FACT_CREATE_TARGET_SQL as SHARED_FACT_CREATE_TARGET_SQL, FACT_EDIT_CHECK_FAILED, FACT_EDIT_REFUSED, type FactEditLinks, resolveFactCreateTarget } from '@app/permissions';
import { PgRowQuery } from '@app/platform-cloud';
import type { RowQueryDb } from '../../events/realtime-socket-access';
import type { RealtimeUser } from '../../middleware/realtime-auth.middleware';
import { callerCanSeeSession } from '../session/session-access-gate';
import { isUuid } from '../utility/safe-path';

/**
 * Create gate for fact/insertfact and fact/insertquickfact, run before realtime.et_fact_insert or any other write.
 * The rule itself (the case exists, the caller is an active member or a platform admin, the document and the
 * session belong to the case) lives once in @app/permissions (fact-create.ts, Phase 7b of the shared-libraries
 * plan); this file adapts it over the app's DbService, adds the session-visibility rule of this host
 * (callerCanSeeSession) and turns its DomainErrors back into the 403 / 500 the fact/* callers expect, with the same
 * messages. nCaseid stays REQUIRED here: this host's DTOs require it and the SP stores it as the fact's case, so a
 * request without one is refused before any query (the shared rule would derive it from the document for coreapi's
 * v1 routes).
 */
export const FACT_CREATE_TARGET_SQL = SHARED_FACT_CREATE_TARGET_SQL;

/** The fields of an InsertFact / InsertQuickFact body the gate reads. */
export interface FactCreateTarget {
  nMasterid?: unknown;
  nCaseid?: unknown;
  nBDid?: unknown;
  nSesid?: unknown;
}

const refused = () => new ForbiddenException('You are not permitted to add facts to this case');

/** Task 31 fix round 3 (I3): what a caller of the gate may ask for. */
export interface FactCreateGateOptions {
  /** Only the fact-create routes (insertquickfact, insertfact, livecapture-context, captureline) set it. */
  allowSessionAssignee?: boolean;
}

export async function assertCanCreateFact(
  db: RowQueryDb,
  user: RealtimeUser | undefined,
  body: FactCreateTarget | undefined,
  opts: FactCreateGateOptions = {},
): Promise<void> {
  if (!user?.userId || !isUuid(user.userId)) throw refused();
  if (!isUuid(body?.nCaseid)) throw refused();
  try {
    await resolveFactCreateTarget(
      new PgRowQuery(db),
      { userId: user.userId, isPlatformAdmin: user.isAdmin === true },
      body,
      { sessionVisible: (nSesid) => callerCanSeeSession(db, user, nSesid), allowSessionAssignee: opts.allowSessionAssignee === true },
    );
  } catch (error) {
    if (!isDomainError(error)) throw error;
    if (error.code === 'forbidden') throw refused();
    throw new InternalServerErrorException('Could not check access to this case');
  }
}

/**
 * Task 31 fix round 4 (Medium open item): the edit rule of the fact edit routes (@app/permissions fact-edit-links.ts) over
 * this app's DbService: the links an edit would add must be of the fact's case, and a session assignee edits only their
 * own unshared fact with no link field. 403 on a refusal, 500 when the look-up failed; run after bCanEdit, before the SP.
 */
export async function assertCanEditFactLinks(
  db: RowQueryDb,
  user: RealtimeUser | undefined,
  nFSid: unknown,
  links: FactEditLinks | null,
): Promise<void> {
  if (!user?.userId || !isUuid(user.userId)) throw new ForbiddenException(FACT_EDIT_REFUSED);
  try {
    await assertFactEditAllowed(new PgRowQuery(db), { userId: user.userId, isPlatformAdmin: user.isAdmin === true }, nFSid, links);
  } catch (error) {
    if (!isDomainError(error)) throw error;
    if (error.code === 'forbidden') throw new ForbiddenException(FACT_EDIT_REFUSED);
    throw new InternalServerErrorException(FACT_EDIT_CHECK_FAILED);
  }
}
