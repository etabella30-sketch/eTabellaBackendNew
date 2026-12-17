import { CASE_OF_REF_SQL, CaseRef, scanCaseRefs } from './case-access-limit';

/** The database port oneCaseOf needs (DbService.rowQuery). */
export interface OneCaseDb { rowQuery(sql: string, params?: unknown[]): Promise<any> }

/** The ids under other names a body can carry: a parent folder, a destination section or folder. */
const OTHER_REF_KEYS: ReadonlyArray<[string, 'nBundleid' | 'nSectionid']> = [
  ['nParentBundleid', 'nBundleid'], ['nToSectionid', 'nSectionid'], ['nToBundleid', 'nBundleid'],
];

/**
 * Documents card (plan 2026-12-11-documents-card): the one case every id of a request body is in (nCaseid, a file, a
 * folder, a section, a parent or destination folder or section), lower case. 'none' when the body names no case, an id
 * is in no case, they are in more than one case or a list is longer than the scan reads; 'down' on a database error.
 */
export async function oneCaseOf(db: OneCaseDb, body: Record<string, unknown>): Promise<string | 'none' | 'down'> {
  const scans = [scanCaseRefs(body), ...OTHER_REF_KEYS.filter(([k]) => body[k] != null).map(([k, as]) => scanCaseRefs({ [as]: body[k] }))];
  if (scans.some((s) => s.overflow)) return 'none';
  const refs: CaseRef[] = scans.flatMap((s) => [...s.refs]);
  const cases = new Set<string>();
  for (const ref of refs) {
    if (ref.kind === 'case') { cases.add(ref.id); continue; }
    const res: any = await db.rowQuery(CASE_OF_REF_SQL[ref.kind], [ref.id]);
    if (!res?.success) return 'down';
    const c = typeof res.data?.[0]?.nCaseid === 'string' ? res.data[0].nCaseid.toLowerCase() : '';
    if (!c) return 'none';
    cases.add(c);
  }
  return cases.size === 1 ? [...cases][0] : 'none';
}
