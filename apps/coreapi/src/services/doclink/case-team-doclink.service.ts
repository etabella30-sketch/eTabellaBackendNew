import { ForbiddenException, Inject, Injectable, InternalServerErrorException } from '@nestjs/common';
import { ModuleRef } from '@nestjs/core';
import { Caller, ROW_QUERY, RowQuery, SP_EXECUTOR, SpExecutor } from '@app/api-kernel';
import { assertCanChangeCaseObjectsAsTeam, CaseAccessGateService, isCaseObjectRefusal, readableCaseObjectIds } from '@app/global/case-access';
import { DbService } from '@app/global/db/pg/db.service';
import { DOCLINK_DELETE_REFUSED, DOCLINK_OWNER_SESSION_ASSIGNED_SQL, parseDocIds } from '@app/permissions';
import { DOCLINK_WRITES, DocLinkDetailFields, DocLinkIdFields, DocLinkService, DocLinkWrites, fetchFailed } from '@app/rt-features/doclink';

/**
 * coreapi's DOCLINK_OPS (IndividualModule): the shared DocLinkService with coreapi's case rule in front of
 * `doclink/docdetail` (Task 20 fix round 1, review I1; owner 2026-12-05 "No, team only": a DocLink is never shared
 * outside the case's team). The shared service keeps the DocLink view rule (the owner or a DMShared recipient); before
 * it, readableCaseObjectIds keeps only the DocLinks of cases the caller is an active member of (TeamRelation
 * cStatus 'A'), or every one for a platform admin, and runs the access limit of those cases (403 case_access_ended
 * while CASE_ACCESS_ENFORCE is on). A DocLink that fails the rule is dropped exactly as the view rule drops one: none
 * left is the SP's own empty result (three empty cursors), a failed look-up the route's failure row.
 * The shared service itself is unchanged (realtime-server binds it as it is); insertdoc / docdelete still go to this
 * app's DoclinkService (DOCLINK_WRITES). The host DbService is found through ModuleRef at call time, the way
 * DocLinkHttpModule finds the writes class: this class is built in that module's injector, which sees only global
 * providers (the kernel ports, CaseAccessGateService).
 */
@Injectable()
export class CaseTeamDocLinkService extends DocLinkService {
  constructor(
    @Inject(SP_EXECUTOR) sp: SpExecutor,
    @Inject(ROW_QUERY) rows: RowQuery,
    @Inject(DOCLINK_WRITES) writes: DocLinkWrites,
    private readonly gate: CaseAccessGateService,
    private readonly moduleRef: ModuleRef,
  ) {
    super(sp, rows, writes);
  }

  async detail(caller: Caller, query: DocLinkDetailFields): Promise<unknown> {
    const asked = parseDocIds(query?.jDocids);
    // A jDocids et_doc_detail could not read: the shared service answers the failure row, as before.
    if (!asked) return super.detail(caller, query);
    let readable: string[];
    try {
      readable = await readableCaseObjectIds(this.gate, this.db(), 'docLink', caller?.userId, asked);
    } catch (error) {
      // The case look-up failed (logged there, never answered): the route's failure row. The access limit's 403 / 503
      // leave as they are.
      if (error instanceof InternalServerErrorException) return fetchFailed();
      throw error;
    }
    if (!readable.length) return [[], [], []];
    return super.detail(caller, { ...query, jDocids: JSON.stringify(readable) });
  }

  /**
   * Task 26 (C1 writes, audit §3.2): doclink/docdelete (also the box relay row doclink.delete, sent with the person's
   * edge token). Before the owner gate and the SP (DOCLINK_WRITES), Task 20 fix round 3 B2's rule for the verified
   * caller: a platform admin, an ACTIVE member of the DocLink's case, or its owner assigned to a session of that case
   * (DOCLINK_OWNER_SESSION_ASSIGNED_SQL); then the access limit of that case (its 403 / 503 pass). A refusal is the
   * owner gate's own 403 words; a failed look-up a 500 with fixed text; nothing is deleted for either.
   */
  async remove(caller: Caller, body: DocLinkIdFields): Promise<unknown> {
    try {
      await assertCanChangeCaseObjectsAsTeam(this.gate, this.db(), 'docLink', caller?.userId, [body?.nDocid], DOCLINK_OWNER_SESSION_ASSIGNED_SQL, DOCLINK_DELETE_REFUSED);
    } catch (error) {
      if (isCaseObjectRefusal(error, DOCLINK_DELETE_REFUSED)) throw new ForbiddenException(DOCLINK_DELETE_REFUSED);
      throw error;
    }
    return super.remove(caller, body);
  }

  private db(): Pick<DbService, 'rowQuery'> {
    return this.moduleRef.get(DbService, { strict: false });
  }
}
