import { BadRequestException, ForbiddenException, InternalServerErrorException, Logger } from '@nestjs/common';
import { DbService } from '@app/global/db/pg/db.service';
import { CASE_ADMIN_ROLE_ID, isObjectId, pgArrayIdList } from '@app/permissions';

const logger = new Logger('AssignBundleGate');

type RowDb = Pick<DbService, 'rowQuery'>;

/** Most documents or folders one assign / unassign request may name. */
export const ASSIGN_BUNDLE_MAX_IDS = 5000;

export const ASSIGN_BUNDLE_REFUSED = 'You are not permitted to change this bundle';
export const ASSIGN_BUNDLE_BAD_REQUEST = 'This request is not valid.';
export const ASSIGN_BUNDLE_CHECK_FAILED = 'Could not check access to this bundle';

/**
 * One row about the target of assign/bundlesassignment, custombundlesassignment and bundlesunassignment, and about
 * every document and folder the request names (security findings V2 and V18, permission audit 2026-12-08). The three
 * procedures act on ids alone: they copied documents of any case into the caller's section, answered their storage
 * paths, and bundlesunassignment deleted folders of any section, the master bundle included.
 *
 * $1 caller, $2 target section, $3 target folder (or null), $4 document ids, $5 folder ids, $6 Case Admin role id.
 *  - cFoldertype / nOwnerid: the target section's type and owner (null row: no such section).
 *  - bAdmin: the caller is an active platform admin. bMember: an active member of the section's case.
 *    bCaseAdmin: holds the Case Admin role on an active row of that case.
 *  - bFolderOk: the target folder is absent, or a folder of the target section.
 *  - nDocs / nFolders: how many of the named documents / folders belong to the SAME case and do not sit in another
 *    person's personal section (a section with an owner is personal: CB, CF, TF), unless that section is the target itself.
 */
export const ASSIGN_BUNDLE_ACCESS_SQL = `
SELECT s."cFoldertype", s."nUserid" AS "nOwnerid",
  EXISTS (SELECT 1 FROM "UserMaster" u WHERE u."nUserid" = $1::uuid AND u."isAdmin" = true AND u."cStatus" = 'A') AS "bAdmin",
  EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nCaseid" = s."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A') AS "bMember",
  EXISTS (SELECT 1 FROM "TeamRelation" tr WHERE tr."nCaseid" = s."nCaseid" AND tr."nUserid" = $1::uuid AND tr."cStatus" = 'A' AND tr."nRoleid" = $6::uuid) AS "bCaseAdmin",
  ($3::uuid IS NULL OR EXISTS (SELECT 1 FROM "BundleMaster" tb WHERE tb."nBundleid" = $3::uuid AND tb."nSectionid" = s."nSectionid")) AS "bFolderOk",
  (SELECT count(DISTINCT bd."nBundledetailid") FROM "BundleDetail" bd
     LEFT JOIN "BundleMaster" bm ON bm."nBundleid" = bd."nBundleid"
     JOIN "SectionMaster" ss ON ss."nSectionid" = COALESCE(bd."nSectionid", bm."nSectionid")
    WHERE bd."nBundledetailid" = ANY($4::uuid[]) AND ss."nCaseid" = s."nCaseid"
      AND (ss."nUserid" IS NULL OR ss."nUserid" = $1::uuid OR ss."nSectionid" = s."nSectionid"))::int AS "nDocs",
  (SELECT count(DISTINCT fb."nBundleid") FROM "BundleMaster" fb
     JOIN "SectionMaster" fs ON fs."nSectionid" = fb."nSectionid"
    WHERE fb."nBundleid" = ANY($5::uuid[]) AND fs."nCaseid" = s."nCaseid"
      AND (fs."nUserid" IS NULL OR fs."nUserid" = $1::uuid OR fs."nSectionid" = s."nSectionid"))::int AS "nFolders"
FROM "SectionMaster" s WHERE s."nSectionid" = $2::uuid
`;

export type AssignBundleAction = 'assign' | 'unassign';

export interface AssignBundleRequest {
  nMasterid?: unknown;
  nSectionid?: unknown;
  nBundleid?: unknown;
  jFiles?: unknown;
  jFolders?: unknown;
}

/** The document ids of custombundlesassignment's jFiles (`[[id, "1-2"], ...]` as JSON text), or null when malformed. */
export function customBundleFileIds(value: unknown): string[] | null {
  if (typeof value !== 'string') return null;
  let parsed: unknown;
  try {
    parsed = JSON.parse(value);
  } catch {
    return null;
  }
  if (!Array.isArray(parsed) || parsed.length > ASSIGN_BUNDLE_MAX_IDS) return null;
  const ids: string[] = [];
  for (const entry of parsed) {
    if (!Array.isArray(entry) || !isObjectId(entry[0])) return null;
    if (entry.length > 1 && !(entry[1] === null || (typeof entry[1] === 'string' && /^[0-9, -]{0,200}$/.test(entry[1])))) return null;
    ids.push(entry[0].toLowerCase());
  }
  return [...new Set(ids)];
}

/**
 * Gate for the three assign-bundle routes, run before their procedure. All or nothing:
 *  - 400 when an id list is malformed, names nothing, or names more than ASSIGN_BUNDLE_MAX_IDS;
 *  - 403 unless the target is a custom-bundle section (CB or CO) of a case the caller is an active member of (or the
 *    caller is a platform admin), the target folder belongs to that section, and every named document and folder
 *    belongs to that same case and is not in another person's personal section;
 *  - unassign (it deletes folders and assignments) on a personal custom bundle also needs its owner, a Case Admin of
 *    the case or a platform admin;
 *  - 500 when the look-up fails. Nothing is written before it passes.
 * `nMasterid` is the token user JwtMiddleware wrote over the client's value.
 */
export async function assertCanAssignBundles(db: RowDb | undefined, body: AssignBundleRequest, action: AssignBundleAction, files: string[] | null = pgArrayIdList(body?.jFiles)): Promise<void> {
  const bad = new BadRequestException({ msg: -1, value: ASSIGN_BUNDLE_BAD_REQUEST });
  const refused = new ForbiddenException({ msg: -1, value: ASSIGN_BUNDLE_REFUSED });
  const failed = new InternalServerErrorException({ msg: -1, value: ASSIGN_BUNDLE_CHECK_FAILED });

  const folders = pgArrayIdList(body?.jFolders);
  if (!files || !folders) throw bad;
  if (files.length + folders.length < 1 || files.length > ASSIGN_BUNDLE_MAX_IDS || folders.length > ASSIGN_BUNDLE_MAX_IDS) throw bad;
  const folderGiven = !(body?.nBundleid === undefined || body?.nBundleid === null || body?.nBundleid === '');
  if (folderGiven && !isObjectId(body.nBundleid)) throw bad;
  if (!isObjectId(body?.nMasterid) || !isObjectId(body?.nSectionid)) throw refused;
  if (!db) throw failed;

  let res: any;
  try {
    res = await db.rowQuery(ASSIGN_BUNDLE_ACCESS_SQL, [body.nMasterid, body.nSectionid, folderGiven ? body.nBundleid : null, files, folders, CASE_ADMIN_ROLE_ID]);
  } catch (error) {
    res = { success: false, error };
  }
  if (!res?.success || !Array.isArray(res.data)) {
    logger.error(`assign bundle access lookup failed: ${res?.error?.message ?? res?.error}`);
    throw failed;
  }
  const row = res.data[0];
  if (!row) throw refused;
  if (row.cFoldertype !== 'CB' && row.cFoldertype !== 'CO') throw refused;
  const admin = row.bAdmin === true;
  if (!admin && row.bMember !== true) throw refused;
  if (row.bFolderOk !== true) throw refused;
  if (Number(row.nDocs) !== files.length || Number(row.nFolders) !== folders.length) throw refused;
  if (action === 'unassign' && row.nOwnerid) {
    const owner = String(row.nOwnerid).toLowerCase() === String(body.nMasterid).toLowerCase();
    if (!owner && !admin && row.bCaseAdmin !== true) throw refused;
  }
}
