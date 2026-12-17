import type { DbService } from '@app/global/db/pg/db.service';

/**
 * Exhibit numbers for the stamper. The redesigned Pagination dialog (owner prototype 2026-12-15) can show
 * "Exhibit number only" or "Tab reference and exhibit number" (jPagination.label 'exhibit' | 'both'); the stamper then
 * needs each file's BundleDetail.cExhibitno. It is read here in one query per run and put on the job as cExhibit.
 * An empty cExhibit means "no exhibit number": the stamper uses the tab reference for that file.
 */
type RowDb = Pick<DbService, 'rowQuery'>;

export const EXHIBIT_SQL =
  'SELECT "nBundledetailid"::text AS "nID", "cExhibitno" FROM "BundleDetail" WHERE "nBundledetailid" = ANY($1::uuid[])';

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const EXHIBIT_MAX = 200;

/** The job's stamp settings as an object (they can arrive as JSON text). */
function styleOf(jPagination: unknown): Record<string, unknown> {
  if (typeof jPagination === 'string') {
    try {
      const parsed = JSON.parse(jPagination);
      return parsed && typeof parsed === 'object' ? parsed : {};
    } catch {
      return {};
    }
  }
  return jPagination && typeof jPagination === 'object' ? (jPagination as Record<string, unknown>) : {};
}

/** True when the settings stamp an exhibit number. Older settings have no label: tab reference only. */
export function needsExhibit(jPagination: unknown): boolean {
  const label = styleOf(jPagination)['label'];
  return label === 'exhibit' || label === 'both';
}

/** One line, single spaces, no control characters, at most 200 characters; '' for nothing. */
export function cleanExhibit(raw: unknown): string {
  if (raw === null || raw === undefined) return '';
  return String(raw)
    .replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/g, '')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, EXHIBIT_MAX);
}

/**
 * Puts cExhibit on every job whose settings show an exhibit number. Returns false when the numbers could not be read:
 * those jobs are then marked bExhibitFailed (they fail, rather than being stamped with something else).
 */
export async function attachExhibits(db: RowDb, jobs: Record<string, any>[], log?: (message: string) => void): Promise<boolean> {
  const needing = (jobs ?? []).filter(job => job && needsExhibit(job['jPagination']));
  if (!needing.length) return true;
  const ids = [...new Set(needing.map(job => String(job['nID'] ?? '')).filter(id => UUID.test(id)))];
  let rows: { nID: string; cExhibitno: unknown }[] = [];
  if (ids.length) {
    let res: { success?: boolean; data?: any[]; error?: string } | undefined;
    try {
      res = await db.rowQuery(EXHIBIT_SQL, [ids]);
    } catch (error) {
      res = { success: false, error: (error as Error)?.message };
    }
    if (!res?.success) {
      log?.(`Exhibit numbers could not be read: ${res?.error ?? 'no answer'}`);
      for (const job of needing) job['bExhibitFailed'] = true;
      return false;
    }
    rows = res.data ?? [];
  }
  const byId = new Map(rows.map(row => [String(row.nID).toLowerCase(), cleanExhibit(row.cExhibitno)]));
  for (const job of needing) job['cExhibit'] = byId.get(String(job['nID'] ?? '').toLowerCase()) ?? '';
  return true;
}
