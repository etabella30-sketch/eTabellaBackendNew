import { Inject, Injectable, InternalServerErrorException, Optional } from '@nestjs/common';
import { ModuleRef } from '@nestjs/core';
import { Caller, ROW_QUERY, RowQuery, SP_EXECUTOR, SpExecutor } from '@app/api-kernel';
import { CaseAccessGateService, teamReadableDocLinkIds } from '@app/global/case-access';
import { DbService } from '@app/global/db/pg/db.service';
import { isObjectId, parseDocIds } from '@app/permissions';
import { DOCLINK_WRITES, DocLinkDetailFields, DocLinkIdFields, DocLinkService, DocLinkWrites, fetchFailed } from '@app/rt-features/doclink';

/**
 * realtime-server's DOCLINK_OPS (TranscriptModule): the shared DocLinkService with the case team in front of the two
 * reads (Task 20 fix round 3, B2; owner 2026-12-05 "Yes, same rule"), the pattern coreapi's CaseTeamDocLinkService
 * set in fix round 1. The shared service keeps the DocLink view rule (the owner or a DMShared recipient); before it,
 * teamReadableDocLinkIds (@app/global/case-access) keeps only the DocLinks the caller may read as a platform admin, an
 * ACTIVE member of the DocLink's case, or the DocLink's OWNER assigned to a session of that case (fix round 2's own-work
 * exception over DocMaster."nUserid"), and runs the access limit of those cases (403 case_access_ended while
 * CASE_ACCESS_ENFORCE is on). What fails is dropped as the view rule drops it: none left is the route's empty answer
 * (three empty cursors / []), a failed look-up its failure row; the SP never runs for either.
 *  - docdetail is also a venue-box relay row (`doclink.detail`). A request the box relays with a person's edge token
 *    (Caller family 'edge-online') goes straight to the shared service, unchanged (fix brief B2 item 2: no edge-token
 *    caller changes in this fix); the edge-token authenticator checks that person's current standing in the case on
 *    every request (F2, realtime-edge-token.ts).
 *  - docshared is cloud only (DocLinkLiveController, not a relay row): the rule applies to every caller.
 * The shared service itself is unchanged (rt-edge binds its relay, never this class). The host DbService is found
 * through ModuleRef at call time: this class is built in DocLinkHttpModule's injector, which sees only global
 * providers (the kernel ports, CaseAccessGateService).
 */
@Injectable()
export class CaseTeamDocLinkService extends DocLinkService {
  constructor(
    @Inject(SP_EXECUTOR) sp: SpExecutor,
    @Inject(ROW_QUERY) rows: RowQuery,
    @Inject(DOCLINK_WRITES) writes: DocLinkWrites,
    // The global CaseAccessModule of RealtimeServerModule provides it. @Optional() lets a module that does not load it
    // (transcript.production-wiring.spec.ts builds TranscriptModule alone) still build: the team rule still runs, and
    // the access limit then cannot pass while CASE_ACCESS_ENFORCE is on (fails closed, 503), as realtime FactService.
    @Optional() private readonly gate: CaseAccessGateService | undefined,
    private readonly moduleRef: ModuleRef,
  ) {
    super(sp, rows, writes);
  }

  async detail(caller: Caller, query: DocLinkDetailFields): Promise<unknown> {
    if (caller?.family === 'edge-online') return super.detail(caller, query);
    const asked = parseDocIds(query?.jDocids);
    // A jDocids et_doc_detail could not read: the shared service answers the failure row, as before.
    if (!asked) return super.detail(caller, query);
    const readable = await this.readable(caller, asked);
    if (readable === null) return fetchFailed();
    if (!readable.length) return [[], [], []];
    return super.detail(caller, { ...query, jDocids: JSON.stringify(readable) });
  }

  async shared(caller: Caller, query: DocLinkIdFields): Promise<unknown> {
    if (!isObjectId(query?.nDocid)) return super.shared(caller, query);
    const readable = await this.readable(caller, [query.nDocid]);
    if (readable === null) return fetchFailed();
    if (!readable.length) return [];
    return super.shared(caller, query);
  }

  /** The ids the team rule keeps; null when a look-up failed (logged there, never answered). The limit's 403 / 503 leave as they are. */
  private async readable(caller: Caller, ids: readonly unknown[]): Promise<string[] | null> {
    try {
      return await teamReadableDocLinkIds(this.gate, this.db(), caller?.userId, ids);
    } catch (error) {
      if (error instanceof InternalServerErrorException) return null;
      throw error;
    }
  }

  private db(): Pick<DbService, 'rowQuery'> {
    return this.moduleRef.get(DbService, { strict: false });
  }
}
