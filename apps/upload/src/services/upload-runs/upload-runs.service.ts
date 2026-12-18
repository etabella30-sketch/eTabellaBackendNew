import { Injectable, Logger } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { DbService } from '@app/global/db/pg/db.service';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { UploadBatchInfo, UploadBatchLookup, UploadRunStore, UploadRuns } from './upload-runs';

/** The batch (UploadMaster.nUPid, its primary key) and its section and folder names; read only. */
export const UPLOAD_BATCH_SQL = `SELECT um."nCaseid", um."nSectionid", um."nBundleid",
  s."cFolder" AS "cSection", b."cBundlename" AS "cFolder"
  FROM public."UploadMaster" um
  LEFT JOIN public."SectionMaster" s ON s."nSectionid" = um."nSectionid"
  LEFT JOIN public."BundleMaster" b ON b."nBundleid" = um."nBundleid"
 WHERE um."nUPid" = $1::uuid
 LIMIT 1`;

/** UPLOAD_PROCESS_RUNS_ENABLED: on unless set to false, 0, off or no. */
export function uploadRunsEnabled(value: unknown): boolean {
  if (value === undefined || value === null) return true;
  const v = String(value).trim().toLowerCase();
  return !['false', '0', 'off', 'no'].includes(v);
}

export function uploadBatchLookup(db: Pick<DbService, 'rowQuery'>): UploadBatchLookup {
  return async (nUPid: string): Promise<UploadBatchInfo | null> => {
    const res = await db.rowQuery(UPLOAD_BATCH_SQL, [nUPid]);
    if (!res?.success) throw new Error(String(res?.error ?? 'the upload batch could not be read'));
    const r = res.data?.[0];
    if (!r) return null;
    return {
      nCaseid: r.nCaseid, nSectionid: r.nSectionid ?? null, nBundleid: r.nBundleid ?? null,
      cSection: r.cSection ?? null, cFolder: r.cFolder ?? null,
    };
  };
}

export function redisRunStore(redis: Pick<RedisDbService, 'getValue' | 'setValueEx'>): UploadRunStore {
  return {
    get: async (key: string) => {
      const v = await redis.getValue(key);
      return typeof v === 'string' ? v : null;
    },
    set: (key: string, value: string, ttlSeconds: number) => redis.setValueEx(key, value, ttlSeconds),
  };
}

/** UploadRuns with the upload app's database, Redis and settings (see upload-runs.ts). */
@Injectable()
export class UploadRunsService extends UploadRuns {
  constructor(db: DbService, redis: RedisDbService, config: ConfigService) {
    const logger = new Logger('upload-runs');
    super(db, redisRunStore(redis), uploadBatchLookup(db), {
      enabled: uploadRunsEnabled(config.get('UPLOAD_PROCESS_RUNS_ENABLED')),
      log: (m: string) => logger.warn(m),
    });
  }
}
