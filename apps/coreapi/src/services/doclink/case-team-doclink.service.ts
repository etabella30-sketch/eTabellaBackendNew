import { Inject, Injectable, InternalServerErrorException } from '@nestjs/common';
import { ModuleRef } from '@nestjs/core';
import { Caller, ROW_QUERY, RowQuery, SP_EXECUTOR, SpExecutor } from '@app/api-kernel';
import { CaseAccessGateService, readableCaseObjectIds } from '@app/global/case-access';
import { DbService } from '@app/global/db/pg/db.service';
import { parseDocIds } from '@app/permissions';
import { DOCLINK_WRITES, DocLinkDetailFields, DocLinkService, DocLinkWrites, fetchFailed } from '@app/rt-features/doclink';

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

  private db(): Pick<DbService, 'rowQuery'> {
    return this.moduleRef.get(DbService, { strict: false });
  }
}
