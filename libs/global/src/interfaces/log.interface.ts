export class logDataMdl {
  nLCatid: number;
  /** The acting user: a uuid since the uuid migration (a number in the old schema). */
  nMasterid: string | number;
  /** Free text the category's log function stores (et_log_user: UserLog.cRemark). Optional. */
  cRemark?: string;
  jData: any
}