import { DbService } from '@app/global/db/pg/db.service';
import { BadRequestException, Injectable } from '@nestjs/common';
import { unsafeFactListQuery, unsafeFilteredListQuery } from '@app/api-kernel';
import { AllListReq, CompanyParams, DocListReq, FactCompParams, FactLinkListReq, FactListReq, HistoryDeleteReq, HistoryExistReq, HistoryInsertReq, MarknavUserlistReq, MarknavUserlistRes, quickMarkParams } from '../../interfaces/marknav.interface';
import { schemaType } from '@app/global/interfaces/db.interface';
import { ownMarkCursors } from '@app/permissions';

/**
 * Task 31 fix round 2 (re-review out of scope 4): a caller with no active team row (the interceptor's assigned-only
 * mark; the controller passes `ownOnly`) gets their own rows only from the lists below; their SPs also read facts shared
 * with the caller. Members get the SP answer unchanged.
 */
export interface OwnRowsOption {
  readonly ownOnly: boolean;
  readonly callerId: string | undefined;
}
/** $1 link ids, $2 fact ids: the links (FMLinks) among $1 that belong to a fact in $2. */
export const OWN_FACT_LINKS_SQL = `SELECT fl."nFMLid" FROM "FMLinks" fl WHERE fl."nFMLid" = ANY($1::uuid[]) AND fl."nFSid" = ANY($2::uuid[])`;
/** $1 fact ids, $2 caller: the facts among $1 the caller owns. */
export const OWN_FACTS_SQL = `SELECT f."nFSid" FROM "FactMaster" f WHERE f."nFSid" = ANY($1::uuid[]) AND f."nUserid" = $2::uuid`;
/** $1 caller, $2 session, $3 document: the companies (null = Unassigned) of the caller's own facts there. */
export const OWN_COMPANIES_SQL = `SELECT DISTINCT cm."nCompanyid" FROM "FactMaster" f
  JOIN "FMContact" fc ON fc."nFSid" = f."nFSid"
  JOIN "ContactMaster" cm ON cm."nContactid" = fc."nContactid"
 WHERE f."nUserid" = $1::uuid AND (f."nSesid" = $2::uuid OR f."nBundledetailid" = $3::uuid)`;

const lcId = (v: unknown): string => String(v ?? '').toLowerCase();
const uuidOrNull = (v: unknown): string | null =>
  typeof v === 'string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v) ? v : null;
// import { OpenFgaService } from '../open-fga/open-fga.service';

@Injectable()
export class MarknavService {
  realTimeSchema: schemaType = 'realtime';

  constructor(
    private db: DbService,
    // private openFga: OpenFgaService,
  ) { }

  /** The ids (lower-case) in `values` the look-up answers, or null when it failed. */
  private async idsFrom(sql: string, params: unknown[], key: string): Promise<Set<string> | null> {
    try {
      const res = await this.db.rowQuery(sql, params);
      if (!res?.success || !Array.isArray(res.data)) return null;
      return new Set(res.data.map((r: any) => lcId(r?.[key])));
    } catch {
      return null;
    }
  }

  async getFactlist(query: FactListReq, own?: OwnRowsOption): Promise<any> {
    // et_navigate_factlist glues cFType and the filter into its SQL (security finding V3): refuse what could leave its place.
    if (unsafeFactListQuery(query as unknown as Record<string, unknown>)) throw new BadRequestException({ msg: -1, value: 'This request is not valid.' });
    query['ref'] = 3;
    // if(query.cFType != 'QF'){
    // let factIds = await this.openFga.listViewableFactIds(query.nUserid);
    // query['jFactids'] = factIds;
    // }
    // console.log('Fact IDs:', factIds);
    // console.log('Query:', query);
    let res = await this.db.executeRef(
      'navigate_factlist',
      query,
      this.realTimeSchema,
    );
    if (res.success) {
      return own?.ownOnly ? ownMarkCursors(res.data, own.callerId ?? '') : res.data;
    } else {
      return [{ msg: -1, value: 'Failed ', error: res.error }];
    }
  }

  async getCompanylist(query: CompanyParams, own?: OwnRowsOption): Promise<any> {
    // let factIds = await this.openFga.listViewableFactIds(query.nUserid);
    // query['jFactids'] = factIds;
    let res = await this.db.executeRef(
      'navigate_fact_companies',
      query,
      this.realTimeSchema,
    );
    if (res.success) {
      if (!own?.ownOnly || !Array.isArray(res.data[0])) return res.data[0];
      const mine = await this.idsFrom(OWN_COMPANIES_SQL, [own.callerId, uuidOrNull(query?.nSesid), uuidOrNull(query?.nBundledetailid)], 'nCompanyid');
      if (!mine) return [];
      return res.data[0].filter((row: any) => mine.has(row?.nCompanyid === null || row?.nCompanyid === undefined ? '' : lcId(row.nCompanyid)));
    } else {
      return [{ msg: -1, value: 'Failed ', error: res.error }];
    }
  }

  async getFactByCompany(query: FactCompParams, own?: OwnRowsOption): Promise<any> {
    if (unsafeFilteredListQuery(query as unknown as Record<string, unknown>)) throw new BadRequestException({ msg: -1, value: 'This request is not valid.' });
    query['ref'] = 3;
    // let factIds = await this.openFga.listViewableFactIds(query.nUserid);
    // query['jFactids'] = factIds;
    let res = await this.db.executeRef(
      'navigate_facts_bycompany',
      query,
      this.realTimeSchema,
    );
    if (res.success) {
      if (!own?.ownOnly) return res.data;
      const cursors = ownMarkCursors(res.data, own.callerId ?? '') as any[];
      if (!Array.isArray(cursors) || !Array.isArray(cursors[2])) return cursors;
      // The link cursor of this SP carries no nFSid: keep the links of the caller's own facts only.
      const facts = (Array.isArray(cursors[0]) ? cursors[0] : []).map((r: any) => r?.nFSid).filter(Boolean);
      const linkIds = cursors[2].map((r: any) => r?.nFMLid).filter(Boolean);
      const keep = facts.length && linkIds.length ? await this.idsFrom(OWN_FACT_LINKS_SQL, [linkIds, facts], 'nFMLid') : new Set<string>();
      return [cursors[0], cursors[1], keep ? cursors[2].filter((r: any) => keep.has(lcId(r?.nFMLid))) : [], ...cursors.slice(3)];
    } else {
      return [{ msg: -1, value: 'Failed ', error: res.error }];
    }
  }

  async getFactlinks(query: FactLinkListReq, own?: OwnRowsOption): Promise<any> {
    let res = await this.db.executeRef('marknav_factlinks', query, this.realTimeSchema);
    if (res.success) {
      if (!own?.ownOnly || !Array.isArray(res.data[0])) return res.data[0];
      const ids = res.data[0].map((r: any) => r?.nFSid).filter(Boolean);
      if (!ids.length) return res.data[0];
      const mine = await this.idsFrom(OWN_FACTS_SQL, [ids, own.callerId], 'nFSid');
      return mine ? res.data[0].filter((r: any) => mine.has(lcId(r?.nFSid))) : [];
    } else {
      return [{ msg: -1, value: 'Failed ', error: res.error }]
    }
  }

  /**
   * Task 31 fix round 3 (M4): et_marknav_doclinks lists the caller's DocLinks OR DocLinks shared with them (DMShared). An
   * assigned-only caller gets the DocLinks they made (row nUserid) only; members get the SP answer unchanged.
   */
  async getDoclinks(query: DocListReq, own?: OwnRowsOption): Promise<any> {
    // query['ref'] = 3;
    let res = await this.db.executeRef('marknav_doclinks', query, this.realTimeSchema);
    if (res.success) {
      if (own?.ownOnly && Array.isArray(res.data)) {
        const me = lcId(own.callerId);
        return res.data.map((cursor: any, i: number) =>
          i === 0 && Array.isArray(cursor) ? cursor.filter((row: any) => !!me && lcId(row?.nUserid) === me) : cursor);
      }
      return res.data;
    } else {
      return [{ msg: -1, value: 'Failed ', error: res.error }]
    }
  }

  async insertHistory(body: HistoryInsertReq): Promise<any> {
    try {
      body.cPermission = 'N';
      const res = await this.db.executeRef('manage_history', body, this.realTimeSchema);
      if (res.success) {
        return res.data[0][0];
      } else {
        return { msg: -1, value: 'Failed to insert history', error: res.error };
      }

    } catch (error) {
      return { msg: -1, value: 'Failed ', error: error }

    }
  }

  async deleteHistory(query: HistoryDeleteReq): Promise<any> {
    try {
      query.cPermission = 'D';
      const res = await this.db.executeRef('manage_history', query, this.realTimeSchema);
      if (res.success) {
        return res.data[0][0];
      } else {
        return { msg: -1, value: 'Failed to delete history', error: res.error };
      }

    } catch (error) {
      return { msg: -1, value: 'Failed ', error: error }

    }
  }

  async getHistoryExist(query: HistoryExistReq): Promise<any> {
    try {
      const res = await this.db.executeRef('marknav_history_exist', query, this.realTimeSchema);
      if (res.success) {
        return res.data[0][0];
      } else {
        return { msg: -1, value: 'Failed to check history exist', error: res.error };
      }

    } catch (error) {
      return { msg: -1, value: 'Failed ', error: error }

    }
  }

  async getMarknavTeamUsers(query: MarknavUserlistReq): Promise<MarknavUserlistRes[]> {
    let res = await this.db.executeRef('marknav_team_user', query, this.realTimeSchema);
    if (res.success) {
      try {
        return res.data[0];
      } catch (error) {
        return [{ msg: -1, value: 'Failed ', error: res.error }]
      }
    } else {
      return [{ msg: -1, value: 'Failed ', error: res.error }]
    }
  }

}
