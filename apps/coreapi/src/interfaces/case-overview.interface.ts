import { ApiProperty } from '@nestjs/swagger';
import { IsOptional, IsString, Matches, MaxLength } from 'class-validator';
import { IsItUUID } from '@app/global/decorator/is-uuid-nullable.decorator';

/** public.et_case_overview_summary (migration 2026-12-16a), called through executeRef. */
export const CASE_OVERVIEW_SUMMARY_SP = 'case_overview_summary';

/**
 * GET case-overview/summary (Admin > Case > Overview, plan .superpowers/sdd/2026-12-16-case-overview, Task 2).
 * The scope (super admin: the whole case; Case Admin: their own teams) is never a field here: CaseOverviewService
 * works it out from the signed-in user, and forbidNonWhitelisted refuses a request that names it.
 */
export class OverviewSummaryReq {
  @ApiProperty({ description: 'Case id', required: true })
  @IsItUUID()
  nCaseid: string;

  /** Set by the JWT middleware from the token, never trusted from the client. */
  @IsOptional()
  @IsItUUID()
  nMasterid?: string;

  @ApiProperty({ description: "Today in the viewer's time zone, YYYY-MM-DD (for documents added today)", required: true })
  @Matches(/^\d{4}-\d{2}-\d{2}$/)
  cDay: string;

  @ApiProperty({ description: "The viewer's IANA time zone, e.g. Europe/London", required: true })
  @IsString()
  @MaxLength(64)
  cTz: string;
}

/** Who sees what: 'case' = every team of the case (super admin); 'team' = the caller's own active teams (Case Admin). */
export type OverviewScope = { readonly scope: 'case' | 'team'; readonly teamIds: readonly string[] };

/** One team's work in the case (no work table has a team column: the creator's active team, see the migration). */
export interface OverviewWorkRow {
  nTeamid: string;
  facts: number;
  qfacts: number;
  issues: number;
  claims: number;
  tasksOpen: number;
  tasksAll: number;
  tasksOverdue: number;
  participants: number;
  marks: number;
}

/** The function's "jSummary", as the service passes it on (work filtered to the scope's teams). */
export interface SummaryJson {
  documents: { total: number; pdf: number; other: number; bytes: number; addedToday: number; failed: number };
  pagination: { pdf: number; paginated: number; notPaginated: number; noTab: number };
  realtime: { sessions: number; published: number; drafts: number; live: number; lastStart: string | null };
  people: { signedInWeek: number };
  work: OverviewWorkRow[];
}
