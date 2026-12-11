import { Injectable, NestMiddleware } from '@nestjs/common';
import { NextFunction, Request, Response } from 'express';
import { DbService } from '@app/global/db/pg/db.service';
import { isCaseAdmin } from '@app/global/middleware/case.admin.middleware';
import { oneCaseOf } from '@app/permissions';
import { VIEW_CASE } from '../case/case-card.middleware';
import { NOT_CASE_ADMIN, missingPeopleKey } from '../team/people-card.middleware';

/**
 * Documents card (plan 2026-12-11-documents-card, owner D1 (a): the admin side now). The Document Store writes of
 * `bundles-creations` need, for anyone but a super admin: an active Case Admin of the case, View case and the
 * function's key on in that case (the rule of the People and Roles cards), and every id the request names in that one
 * case. A private section's folders (Private Bundle, My Folders, Team Folders: the app side, keys with a later card)
 * stay with their owner or a case admin of the case. Membership itself is checked again after this by the global
 * CaseAccessInterceptor.
 */
export const DOCS = {
  CREATE_FOLDER: 'docs.create_folder',
  RENAME: 'docs.rename_file_or_folder',
  EDIT_DETAILS: 'docs.edit_file_details',
  EDIT_REFERENCES: 'docs.edit_tab_and_folder_references',
  EDIT_COLUMNS: 'docs.edit_columns_in_bulk',
  MOVE: 'docs.move_files',
  COPY: 'docs.copy_files',
  IMPORT_TABS: 'docs.import_tabs_from_excel',
} as const;

/** The refusal sentence of each key; the front end adds who can give access. */
export const DOCS_DENIED: Record<string, string> = {
  [VIEW_CASE]: 'You do not have permission to view this case.',
  [DOCS.CREATE_FOLDER]: 'You do not have permission to create folders in this case.',
  [DOCS.RENAME]: 'You do not have permission to rename files or folders in this case.',
  [DOCS.EDIT_DETAILS]: 'You do not have permission to edit file details in this case.',
  [DOCS.EDIT_REFERENCES]: 'You do not have permission to edit tab and folder references in this case.',
  [DOCS.EDIT_COLUMNS]: 'You do not have permission to edit columns in bulk in this case.',
  [DOCS.MOVE]: 'You do not have permission to move files in this case.',
  [DOCS.COPY]: 'You do not have permission to copy files in this case.',
  [DOCS.IMPORT_TABS]: 'You do not have permission to import tabs from Excel in this case.',
};

export const DOCS_NOT_ONE_CASE = 'The files and folders named are not all in one case.';
export const DOCS_NOT_CHECKED = 'Your permissions could not be checked. Try again.';
export const PRIVATE_FOLDER_REFUSAL = 'Only its owner or a case admin can change a private folder.';
const FOLDER_NOT_IN_SECTION = 'The folder is not in that section.';

/** $1 = section id: the section, its case and its owner (null for a shared section: Master Bundle, Transcripts...). */
export const SECTION_SQL = `SELECT "nSectionid", "nCaseid", "nUserid" FROM "SectionMaster" WHERE "nSectionid" = $1::uuid LIMIT 1`;
/** $1 = folder id: the section the folder is in, its case and its owner. */
export const BUNDLE_SECTION_SQL = `SELECT s."nSectionid", s."nCaseid", s."nUserid" FROM "BundleMaster" b JOIN "SectionMaster" s ON s."nSectionid" = b."nSectionid" WHERE b."nBundleid" = $1::uuid LIMIT 1`;

const UUID_TEXT = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const lower = (v: unknown) => (typeof v === 'string' ? v.toLowerCase() : '');
const bodyOf = (req: Request) => (req.body ?? {}) as Record<string, unknown>;
type Refusal = { message: string; cCode?: string; cKey?: string };

const caseRefusal = (answer: 'none' | 'down'): Refusal =>
  ({ message: answer === 'down' ? DOCS_NOT_CHECKED : DOCS_NOT_ONE_CASE, cCode: 'permission_denied' });

/** null when the caller is an active case admin of the case with View case and `key` on; else the 403 body. */
async function docsKeyRefusal(db: DbService, nCaseid: string, nUserid: unknown, key: string): Promise<Refusal | null> {
  const missing = await missingPeopleKey(db, nCaseid, nUserid, [key]);
  if (!missing) return null;
  if (missing === NOT_CASE_ADMIN) return { message: 'Case Admin rights required' };
  return { message: DOCS_DENIED[missing] ?? 'You do not have permission to do this in this case.', cCode: 'permission_denied', cKey: missing };
}

/** One Document Store write: one case, then the case admin, View case and `key`. */
abstract class DocsKeyMiddleware implements NestMiddleware {
  protected abstract readonly key: string;
  constructor(protected readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    const body = bodyOf(req);
    const nCaseid = await oneCaseOf(this.db, body);
    if (nCaseid === 'none' || nCaseid === 'down') return res.status(403).json(caseRefusal(nCaseid));
    const refusal = await docsKeyRefusal(this.db, nCaseid, body['nMasterid'], this.key);
    if (refusal) return res.status(403).json(refusal);
    next();
  }
}

/** `POST bundles-creations/renamefile`: Rename file or folder. */
@Injectable()
export class DocsRenameFileMiddleware extends DocsKeyMiddleware {
  protected readonly key = DOCS.RENAME;
  constructor(db: DbService) { super(db); }
}

/** `POST bundles-creations/updatebundledetail` ("Edit details"): Edit file details. */
@Injectable()
export class DocsEditDetailsMiddleware extends DocsKeyMiddleware {
  protected readonly key = DOCS.EDIT_DETAILS;
  constructor(db: DbService) { super(db); }
}

/** `POST bundles-creations/updatetab` and `updatetag`: Edit tab and folder references. */
@Injectable()
export class DocsReferencesMiddleware extends DocsKeyMiddleware {
  protected readonly key = DOCS.EDIT_REFERENCES;
  constructor(db: DbService) { super(db); }
}

/** `POST bundles-creations/updatedetails` ("Edit columns"): Edit columns in bulk. */
@Injectable()
export class DocsColumnsMiddleware extends DocsKeyMiddleware {
  protected readonly key = DOCS.EDIT_COLUMNS;
  constructor(db: DbService) { super(db); }
}

/** `POST bundles-creations/movefiles`: Move files. */
@Injectable()
export class DocsMoveMiddleware extends DocsKeyMiddleware {
  protected readonly key = DOCS.MOVE;
  constructor(db: DbService) { super(db); }
}

/** `POST bundles-creations/copyfiles`: Copy files. */
@Injectable()
export class DocsCopyMiddleware extends DocsKeyMiddleware {
  protected readonly key = DOCS.COPY;
  constructor(db: DbService) { super(db); }
}

/** `POST bundles-creations/updatetabs` ("Tabs in Excel", Save): Import tabs from Excel. */
@Injectable()
export class DocsImportTabsMiddleware extends DocsKeyMiddleware {
  protected readonly key = DOCS.IMPORT_TABS;
  constructor(db: DbService) { super(db); }
}

/**
 * `POST bundles-creations/bundlebuilder`: 'N' a new folder, 'E' a folder's new name; anything else is refused before
 * the procedure (it knows only these two). The section is read from the database (for 'E' the folder's own section; a
 * parent folder must be in the section named). A shared section needs Create folder ('N') or Rename ('E') as above; a
 * private section (one with an owner) is its owner's or a case admin's, as the app side uses it today.
 */
@Injectable()
export class DocsFolderMiddleware implements NestMiddleware {
  constructor(private readonly db: DbService) {}

  async use(req: Request, res: Response, next: NextFunction) {
    if (req['isAdmin'] === true) return next();
    const body = bodyOf(req);
    const permission = body['permission'];
    if (permission !== 'N' && permission !== 'E') return res.status(403).json({ message: 'Invalid request', cCode: 'permission_denied' });
    const nCaseid = await oneCaseOf(this.db, body);
    if (nCaseid === 'none' || nCaseid === 'down') return res.status(403).json(caseRefusal(nCaseid));

    const read = async (sql: string, id: unknown): Promise<Record<string, unknown> | null | 'down'> => {
      if (typeof id !== 'string' || !UUID_TEXT.test(id)) return null;
      const r: any = await this.db.rowQuery(sql, [id]);
      if (!r?.success) return 'down';
      return r.data?.[0] ?? null;
    };
    const section = permission === 'E' ? await read(BUNDLE_SECTION_SQL, body['nBundleid']) : await read(SECTION_SQL, body['nSectionid']);
    if (section === 'down') return res.status(403).json(caseRefusal('down'));
    if (!section || lower(section['nCaseid']) !== nCaseid) return res.status(403).json(caseRefusal('none'));
    const sectionId = lower(section['nSectionid']);
    if (permission === 'E' && body['nSectionid'] != null && lower(body['nSectionid']) !== sectionId) {
      return res.status(403).json({ message: FOLDER_NOT_IN_SECTION, cCode: 'permission_denied' });
    }
    if (permission === 'N' && body['nParentBundleid'] != null) {
      const parent = await read(BUNDLE_SECTION_SQL, body['nParentBundleid']);
      if (parent === 'down') return res.status(403).json(caseRefusal('down'));
      if (!parent || lower(parent['nSectionid']) !== sectionId) {
        return res.status(403).json({ message: FOLDER_NOT_IN_SECTION, cCode: 'permission_denied' });
      }
    }

    if (section['nUserid'] != null) {
      if (lower(section['nUserid']) === lower(body['nMasterid'])) return next();
      if (typeof body['nMasterid'] === 'string' && (await isCaseAdmin(this.db, nCaseid, body['nMasterid']))) return next();
      return res.status(403).json({ message: PRIVATE_FOLDER_REFUSAL, cCode: 'not_owner' });
    }
    const refusal = await docsKeyRefusal(this.db, nCaseid, body['nMasterid'], permission === 'N' ? DOCS.CREATE_FOLDER : DOCS.RENAME);
    if (refusal) return res.status(403).json(refusal);
    next();
  }
}
