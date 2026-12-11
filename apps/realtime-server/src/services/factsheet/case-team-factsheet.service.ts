import { Inject, Injectable, InternalServerErrorException, Optional } from '@nestjs/common';
import { ModuleRef } from '@nestjs/core';
import { Caller, EVENT_DELIVERY, EventDelivery, ROW_QUERY, RowQuery, SP_EXECUTOR, SpExecutor } from '@app/api-kernel';
import { assertCanReadFactAsTeam, CaseAccessGateService, isCaseObjectRefusal } from '@app/global/case-access';
import { DbService } from '@app/global/db/pg/db.service';
import { FACT_NOT_VIEWABLE } from '@app/permissions';
import { FACTSHEET_NOT_VIEWABLE, FactsheetQueryFields, FactsheetService, FETCH_FAILED } from '@app/rt-features/factsheet';

/** What the team rule answered: the caller may read, may not (the route's refusal body), or a look-up failed. */
type TeamRead = 'read' | 'refused' | 'failed';

/**
 * realtime-server's FACTSHEET_OPS (TranscriptModule): the shared FactsheetService with the case team in front of the
 * reads (Task 26, C1 reads; Task 20 fix round 3 B2's rule, owner 2026-12-05 "Yes, same rule"), the pattern
 * CaseTeamDocLinkService set. Before the shared service's fact view rule (owner or FMShared recipient),
 * assertCanReadFactAsTeam (@app/global/case-access) requires a platform admin, an ACTIVE member of the FACT's case, or
 * the FACT's owner assigned to a session of that case, and runs the access limit of that case (403 case_access_ended
 * while CASE_ACCESS_ENFORCE is on). A refusal is the route's existing refusal body (detail / permissions: the
 * not-viewable row; the lists: [] / three empty cursors), no SP; a failed look-up the failure row.
 *  - detail, shared, issues, contacts, tasks and links are also venue-box relay rows (factsheet.*). A request the box
 *    relays with a person's edge token runs the same rule (as doclink/docdetail, Task 20 fix round 3b I1).
 *  - permissions and annotation are cloud only (FactsheetLiveController).
 * The writes (save, delete, unshare) keep the shared service's rules. The shared service itself is unchanged (rt-edge
 * binds its relay, never this class). The host DbService is found through ModuleRef at call time: this class is built
 * in FactsheetRealtimeHttpModule's injector, which sees only global providers (the kernel ports, CaseAccessGateService).
 */
@Injectable()
export class CaseTeamFactsheetService extends FactsheetService {
  constructor(
    @Inject(SP_EXECUTOR) sp: SpExecutor,
    @Inject(ROW_QUERY) rows: RowQuery,
    @Inject(EVENT_DELIVERY) events: EventDelivery,
    // The global CaseAccessModule of RealtimeServerModule provides it. @Optional() lets a module that does not load it
    // (transcript.production-wiring.spec.ts builds TranscriptModule alone) still build: the team rule still runs, and
    // the access limit then cannot pass while CASE_ACCESS_ENFORCE is on (fails closed, 503).
    @Optional() private readonly gate: CaseAccessGateService | undefined,
    private readonly moduleRef: ModuleRef,
  ) {
    super(sp, rows, events);
  }

  async detail(caller: Caller, query: FactsheetQueryFields): Promise<unknown> {
    return this.afterTeam(caller, query, () => ({ ...FACTSHEET_NOT_VIEWABLE }), () => super.detail(caller, query));
  }

  async permissions(caller: Caller, query: FactsheetQueryFields): Promise<unknown> {
    return this.afterTeam(caller, query, () => ({ ...FACTSHEET_NOT_VIEWABLE }), () => super.permissions(caller, query));
  }

  async shared(caller: Caller, query: FactsheetQueryFields): Promise<unknown> {
    return this.afterTeam(caller, query, () => [], () => super.shared(caller, query));
  }

  async issues(caller: Caller, query: FactsheetQueryFields): Promise<unknown> {
    return this.afterTeam(caller, query, () => [], () => super.issues(caller, query));
  }

  async contacts(caller: Caller, query: FactsheetQueryFields): Promise<unknown> {
    return this.afterTeam(caller, query, () => [], () => super.contacts(caller, query));
  }

  async tasks(caller: Caller, query: FactsheetQueryFields): Promise<unknown> {
    return this.afterTeam(caller, query, () => [[], [], []], () => super.tasks(caller, query));
  }

  async links(caller: Caller, query: FactsheetQueryFields): Promise<unknown> {
    return this.afterTeam(caller, query, () => [], () => super.links(caller, query));
  }

  async annotation(caller: Caller, query: FactsheetQueryFields): Promise<unknown> {
    return this.afterTeam(caller, query, () => [], () => super.annotation(caller, query));
  }

  private async afterTeam(caller: Caller, query: FactsheetQueryFields, refused: () => unknown, read: () => Promise<unknown>): Promise<unknown> {
    const team = await this.teamRead(caller, query);
    if (team === 'refused') return refused();
    if (team === 'failed') return { msg: -1, value: FETCH_FAILED };
    return read();
  }

  /** The team rule for the verified caller (never the request's nMasterid). The limit's 403 / 503 leave as they are. */
  private async teamRead(caller: Caller, query: FactsheetQueryFields): Promise<TeamRead> {
    try {
      await assertCanReadFactAsTeam(this.gate, this.db(), caller?.userId, query?.nFSid, FACT_NOT_VIEWABLE);
      return 'read';
    } catch (error) {
      if (isCaseObjectRefusal(error, FACT_NOT_VIEWABLE)) return 'refused';
      if (error instanceof InternalServerErrorException) return 'failed';
      throw error;
    }
  }

  private db(): Pick<DbService, 'rowQuery'> {
    return this.moduleRef.get(DbService, { strict: false });
  }
}
