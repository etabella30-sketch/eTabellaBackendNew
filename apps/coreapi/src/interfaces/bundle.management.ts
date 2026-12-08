import { IsItUUID } from "@app/global/decorator/is-uuid-nullable.decorator";
import { ApiProperty } from "@nestjs/swagger";
import { is } from "cheerio/lib/api/traversing";
import { Transform, Type } from "class-transformer";
import { ArrayMaxSize, ArrayMinSize, IsArray, IsBoolean, IsIn, IsNotEmpty, IsNumber, IsOptional, IsString, IsUUID, MaxLength, ValidateNested } from "class-validator";


export class SectionBuildReq {

  @ApiProperty({ example: 0, description: 'Section id', required: false })
  @IsItUUID()
  @IsOptional()
  nSectionid?: string;


  @ApiProperty({ example: '', description: 'Folder Name', required: true })
  @IsString()
  @IsNotEmpty()
  cFolder: string;

  @ApiProperty({ example: '', description: 'Folder type', required: true })
  @IsString()
  @IsNotEmpty()
  cFoldertype: string;

  @ApiProperty({ example: 0, description: 'Case id', required: true })
  @IsItUUID()
  nCaseid: string;

  @ApiProperty({ example: 'N', description: 'Permission', required: true })
  @IsString()
  @IsNotEmpty()
  permission: string;

  @IsItUUID()
  nMasterid?: string;

}





export class SectionBuildRes {
  nSectionid?: string;
  msg?: Number;
  value?: string;
  error?: any;
}



export class BundleBuildReq {

  @ApiProperty({ example: 0, description: 'Bundle id', required: false })
  @IsItUUID()
  @IsOptional()
  nBundleid?: string;


  @ApiProperty({ example: 0, description: 'Section id', required: true })
  @IsItUUID()
  nSectionid: string;


  @ApiProperty({ example: '', description: 'Bundle Name', required: true })
  @IsString()
  @IsNotEmpty()
  cBundlename: string;


  @ApiProperty({ example: 0, description: 'Pparent Bundle id', required: false })
  @IsItUUID()
  @IsOptional()
  nParentBundleid?: string;

  @ApiProperty({ example: 0, description: 'Case id', required: true })
  @IsItUUID()
  nCaseid: string;

  @ApiProperty({ example: 'N', description: 'Permission', required: true })
  @IsString()
  @IsNotEmpty()
  permission: string;

  @IsItUUID()
  nMasterid?: string;

}




export class BundleBuildRes {
  nBundleid?: string;
  msg?: Number;
  value?: string;
  error?: any;
}





export class FileRenameReq {

  @ApiProperty({ example: 0, description: 'Bundle id', required: false })
  @IsItUUID()
  nBundleid?: string;


  @ApiProperty({ example: 0, description: 'Section id', required: true })
  @IsItUUID()
  nSectionid: string;


  @ApiProperty({ example: 0, description: 'Bundle id', required: true })
  @IsItUUID()
  nBundledetailid?: string;

  @ApiProperty({ example: '', description: 'File Name', required: true })
  @IsString()
  @IsNotEmpty()
  cFilename: string;


  @ApiProperty({ example: 0, description: 'Case id', required: true })
  @IsItUUID()
  nCaseid: string;

  @IsItUUID()
  nMasterid?: string;

}



export class FileRenameRes {
  msg?: Number;
  value?: string;
  error?: any;
}




export class PermissionReq {

  @ApiProperty({ example: 0, description: 'Bundle id', required: false })
  @IsOptional()
  @IsItUUID()
  nBundleid?: string;

  @ApiProperty({ example: 0, description: 'Bundle Detail id', required: true })
  @IsOptional()
  @IsItUUID()
  nBundledetailid?: string;

  @ApiProperty({ example: 0, description: 'User id', required: true })
  @IsOptional()
  @IsItUUID()
  nUserid: string;

  @ApiProperty({ example: 0, description: 'Team id', required: true })
  @IsItUUID()
  nTeamid: string;

  @ApiProperty({ example: true, description: 'Bundle id', required: true })
  @IsBoolean()
  bPermit?: boolean;

  @ApiProperty({ example: 0, description: 'Case id', required: true })
  @IsItUUID()
  nCaseid: string;

  @IsItUUID()
  nMasterid?: string;

}

export class PermissionRes {
  msg?: Number;
  value?: string;
  error?: any;
}






export class DeleteBundlesReq {

  @ApiProperty({ example: 0, description: 'Case id', required: true })
  @IsItUUID()
  nCaseid: string;

  @ApiProperty({ example: '{1,2,3}', description: 'Bundle ids as PostgreSQL array string', required: true })
  @IsString()
  jFolders: string;

  @ApiProperty({ example: '{1,2,3}', description: 'Bundle detail ids as PostgreSQL array string', required: true })
  @IsString()
  jFiles: string;  // Changed to an array of integers

  @IsItUUID()
  nMasterid?: string;
}



export class PasteBundlesReq {

  @ApiProperty({ example: '{1,2,3}', description: 'Bundle ids as PostgreSQL array string', required: true })
  @IsString()
  jFolders: string;

  @ApiProperty({ example: '{1,2,3}', description: 'Bundle detail ids as PostgreSQL array string', required: true })
  @IsString()
  jFiles: string;  // Changed to an array of integers


  @ApiProperty({ example: 'Cut/Copy', description: 'type Cut/Copy must be a number string conforming to the specified constraints', required: true })
  @IsString()
  type: string;  // Changed to an array of integers

  @ApiProperty({ example: '', description: 'nBundleid must be a number conforming to the specified constraints', required: true })
  @IsOptional()
  @IsItUUID()
  nBundleid?: string;  // Changed to an array of integers

  @ApiProperty({ example: '', description: 'nSectionid must be a number conforming to the specified constraints', required: true })
  @IsItUUID()
  nSectionid: string;  // Changed to an array of integers



  @IsItUUID()
  nMasterid?: string;
}



export class UndoBundlesReq {

  @ApiProperty({ example: '{1,2,3}/[[1,2],[2,3]]', description: 'Bundle ids as PostgreSQL array string', required: true })
  @IsString()
  jFolders: any;

  @ApiProperty({ example: '{1,2,3}/[[1,2],[2,3]]', description: 'Bundle detail ids as PostgreSQL array string', required: true })
  @IsString()
  jFiles: any;  // Changed to an array of integers

  @ApiProperty({ example: 'Cut/Copy', description: 'type Cut/Copy must be a number string conforming to the specified constraints', required: true })
  @IsString()
  type: string;  // Changed to an array of integers

  @ApiProperty({ example: '', description: 'nBundleid must be a number conforming to the specified constraints', required: true })
  @IsItUUID()
  nBundleid: string;  // Changed to an array of integers

  @ApiProperty({ example: '', description: 'nSectionid must be a number conforming to the specified constraints', required: true })
  @IsItUUID()
  nSectionid: string;  // Changed to an array of integers

  @IsItUUID()
  nMasterid?: string;
}


/*
class BundleMaster {
  @ApiProperty({ example: 0, description: 'Bundle id', required: true })
  @IsNumber()
  id: number;
}


class BundleDetail {
  @ApiProperty({ example: 0, description: 'BundleDetail id', required: true })
  @IsNumber()
  id: number;
}

export class DeleteBundlesReq {

  @ApiProperty({ type: [BundleMaster], description: 'User Details', required: true })
  @IsArray()
  @ValidateNested({ each: true })
  @Type(() => BundleMaster)
  jFolders: BundleMaster[];

  @ApiProperty({ type: [BundleDetail], description: 'User Details', required: true })
  @IsArray()
  @ValidateNested({ each: true })
  @Type(() => BundleDetail)
  jFiles: BundleDetail[];

  @IsNumber()
  nMasterid?: number;
}*/

export class DeleteBundlesRes {
  msg: Number;
  value: string;
  error?: any;
}


export class PasteBundlesRes {
  msg: Number;
  value: string;
  error?: any;
  data?: any;
}


export class UndoBundlesRes {
  msg: Number;
  value: string;
  error?: any;
}






export class updateBundleDetailReq {

  @ApiProperty({ example: 0, description: 'Bundle detail id', required: false })
  @IsItUUID()
  nBundledetailid?: string;

  @ApiProperty({ example: '', description: 'Exhibit no', required: true })
  @IsString()
  cExhibitno: string;

  @ApiProperty({ example: '', description: 'File name', required: true })
  @IsString()
  cFilename: string;

  @ApiProperty({ example: '', description: 'Description', required: true })
  @IsString()
  cDescription: string;

  @ApiProperty({ example: '', description: 'Interest date', required: true })
  @IsString()
  dIntrestDt: string;

  @ApiProperty({ example: '', description: 'Tab date', required: true })
  @IsString()
  cTab: string;

  @ApiProperty({ example: '', description: 'Author', required: true })
  @IsString()
  @IsOptional()
  cAuthor: string;


  @IsItUUID()
  nMasterid?: string;

}


export class updateBundleDetailRes {
  msg: Number;
  value: string;
  error?: any;
}







export class updateBundleReq {

  @ApiProperty({ example: 0, description: 'Bundle id', required: false })
  @IsItUUID()
  nBundleid?: string;

  @ApiProperty({ example: '', description: 'Bundle tag', required: true })
  @IsString()
  @IsNotEmpty()
  cBundletag: string;

  @ApiProperty({ example: false, description: 'Bundle tag', required: true })
  @IsBoolean()
  @IsOptional()
  bisAutoassign: boolean;

  @IsItUUID()
  nMasterid?: string;

}



export class updateTabReq {

  @ApiProperty({ example: 0, description: 'Bundle detail id', required: false })
  @IsItUUID()
  nBundledetailid?: string;

  @ApiProperty({ example: 0, description: 'Bundle detail id', required: true })
  @IsOptional()
  @IsItUUID()
  nBundleid?: string;

  @ApiProperty({ example: 0, description: 'Bundle detail id', required: true })
  @IsItUUID()
  nSectionid?: string;

  @ApiProperty({ example: 0, description: 'Bundle detail id', required: true })
  @IsString()
  cTab?: string;

  @ApiProperty({ example: false, description: 'Bundle tag', required: true })
  @IsBoolean()
  @IsOptional()
  bisAutoassign: boolean;

  @ApiProperty({ example: '', description: 'bundles', required: false })
  @IsString()
  @IsNotEmpty()
  bundle: string;

  @IsItUUID()
  nMasterid?: string;

}


/** Most documents one bulk tab save may change (admin "Edit tabs" page and the Excel upload). */
export const UPDATE_TABS_MAX = 500;
/** Size of "BundleDetail"."cTab" (varchar(50)). */
export const UPDATE_TAB_MAX = 50;

export class updateTabsItem {
  @IsUUID()
  nBundledetailid: string;

  /** The new tab reference; '' clears it. */
  @IsString()
  @MaxLength(UPDATE_TAB_MAX)
  cTab: string;
}

/** POST bundles-creations/updatetabs: set the tab references of many documents of one case folder at once. */
/** Admin > Case > Documents page-numbering overview of one section (GET bundles-creations/paginationoverview). */
export class paginationOverviewReq {
  @ApiProperty({ description: 'Case id', required: true })
  @IsUUID()
  nCaseid: string;

  @ApiProperty({ description: 'Section (top folder) id', required: true })
  @IsUUID()
  nSectionid: string;

  /** Set by the JWT middleware from the token. */
  @IsOptional()
  @IsUUID()
  nMasterid?: string;
}

/** The two lists behind the figures of the pagination strip (GET bundles-creations/paginationfiles). */
export const PAGINATION_FILE_STATES = ['unnumbered', 'notab'] as const;
export type PaginationFileState = (typeof PAGINATION_FILE_STATES)[number];
/** At most this many files are sent; the answer says how many there are in all. */
export const PAGINATION_FILES_MAX = 500;

/** Admin > Case > Documents: the files of one section not paginated / without a tab, with their folders (read only). */
export class paginationFilesReq {
  @ApiProperty({ description: 'Case id', required: true })
  @IsUUID()
  nCaseid: string;

  @ApiProperty({ description: 'Section (top folder) id', required: true })
  @IsUUID()
  nSectionid: string;

  @ApiProperty({ description: "'unnumbered' (not paginated) or 'notab' (without a tab reference)", required: true })
  @IsIn(PAGINATION_FILE_STATES as unknown as string[])
  cState: PaginationFileState;

  /** Set by the JWT middleware from the token. */
  @IsOptional()
  @IsUUID()
  nMasterid?: string;
}

export class updateTabsReq {
  @ApiProperty({ description: 'Case id', required: true })
  @IsUUID()
  nCaseid: string;

  @ApiProperty({ description: 'Section (top folder) id the documents belong to', required: true })
  @IsUUID()
  nSectionid: string;

  @ApiProperty({ description: 'Documents and their new tab references', required: true, type: [updateTabsItem] })
  @IsArray()
  @ArrayMinSize(1)
  @ArrayMaxSize(UPDATE_TABS_MAX)
  @ValidateNested({ each: true })
  @Type(() => updateTabsItem)
  jTabs: updateTabsItem[];

  @ApiProperty({ description: 'Where the change came from (e.g. the uploaded file name), kept in the batch log', required: false })
  @IsOptional()
  @IsString()
  @MaxLength(200)
  cSource?: string;

  @IsItUUID()
  nMasterid?: string;
}


/** Most rows (files + folders) one "Edit columns" save may send (et_admin_update_bundle_details checks it again). */
export const UPDATE_DETAILS_MAX = 500;

/** One file of an "Edit columns" save: a column left out is not changed; '' clears Tab, Exhibit no. and Date. */
export class updateDetailsFile {
  @IsUUID()
  nBundledetailid: string;

  @IsOptional() @IsString() @MaxLength(50)
  cTab?: string;

  @IsOptional() @IsString() @MaxLength(500)
  cFilename?: string;

  @IsOptional() @IsString() @MaxLength(100)
  cExhibitno?: string;

  /** Free text, as the server has always kept it. */
  @IsOptional() @IsString() @MaxLength(250)
  dIntrestDt?: string;
}

/** One folder of an "Edit columns" save: its reference (the Bundle column of its files). */
export class updateDetailsFolder {
  @IsUUID()
  nBundleid: string;

  @IsString() @MaxLength(50)
  cBundletag: string;
}

/** POST bundles-creations/updatedetails: Bundle, Tab, Name, Exhibit no. and Date of many rows of one section at once. */
export class updateDetailsReq {
  @ApiProperty({ description: 'Case id', required: true })
  @IsUUID()
  nCaseid: string;

  @ApiProperty({ description: 'Section (top folder) id the rows belong to', required: true })
  @IsUUID()
  nSectionid: string;

  @ApiProperty({ description: 'Files and their changed columns', required: true, type: [updateDetailsFile] })
  @IsArray()
  @ArrayMaxSize(UPDATE_DETAILS_MAX)
  @ValidateNested({ each: true })
  @Type(() => updateDetailsFile)
  jFiles: updateDetailsFile[];

  @ApiProperty({ description: 'Folders and their new references', required: true, type: [updateDetailsFolder] })
  @IsArray()
  @ArrayMaxSize(UPDATE_DETAILS_MAX)
  @ValidateNested({ each: true })
  @Type(() => updateDetailsFolder)
  jFolders: updateDetailsFolder[];

  @ApiProperty({ description: 'Where the change came from, kept in the batch log', required: false })
  @IsOptional()
  @IsString()
  @MaxLength(200)
  cSource?: string;

  @IsItUUID()
  nMasterid?: string;
}


/** Files and folders picked at once for Move to / Copy to (et_admin_move_bundles / et_admin_copy_bundles check it again). */
export const MOVE_COPY_MAX = 500;

/**
 * POST bundles-creations/movefiles and /copyfiles (Admin > Case > Documents): move or copy files and folders to a folder
 * of the same case. nToBundleid null = the top of the section nToSectionid.
 */
export class moveCopyFilesReq {
  @ApiProperty({ description: 'Case id', required: true })
  @IsUUID()
  nCaseid: string;

  @ApiProperty({ description: 'Folder ids (whole trees are moved / copied)', required: true, type: [String] })
  @IsArray()
  @ArrayMaxSize(MOVE_COPY_MAX)
  @IsUUID(undefined, { each: true })
  jFolders: string[];

  @ApiProperty({ description: 'Document ids', required: true, type: [String] })
  @IsArray()
  @ArrayMaxSize(MOVE_COPY_MAX)
  @IsUUID(undefined, { each: true })
  jFiles: string[];

  @ApiProperty({ description: 'Destination section (top folder) id', required: true })
  @IsUUID()
  nToSectionid: string;

  @ApiProperty({ description: 'Destination folder id; null = the top of the section', required: false })
  @IsOptional()
  @IsUUID()
  nToBundleid?: string | null;

  @IsItUUID()
  nMasterid?: string;
}


export class updateBundleRes {
  msg: Number;
  value: string;
  error?: any;
  data?: any;
}




export class UserSectionBuildReq {

  @ApiProperty({ example: 0, description: 'Section id', required: false })
  @IsItUUID()
  nSectionid?: string;


  @ApiProperty({ example: '', description: 'Folder Name', required: true })
  @IsString()
  @IsNotEmpty()
  cFolder: string;


  @ApiProperty({ example: '', description: 'Folder Type', required: true })
  @IsString()
  @IsNotEmpty()
  cFoldertype: string;


  @ApiProperty({ example: 0, description: 'Case id', required: true })
  @IsItUUID()
  nCaseid: string;

  @ApiProperty({ example: 'N', description: 'Permission', required: true })
  @IsString()
  @IsNotEmpty()
  permission: string;

  @IsItUUID()
  nMasterid?: string;

}




export class downloadSFileReq {

  @ApiProperty({ example: '{1,2,3}', description: 'Bundle ids as PostgreSQL array string', required: true })
  @IsString()
  jFolders: string;

  @ApiProperty({ example: '{1,2,3}', description: 'Bundle detail ids as PostgreSQL array string', required: true })
  @IsString()
  jFiles: string;  // Changed to an array of integers

  @ApiProperty({ example: '', description: 'nBundleid must be a number conforming to the specified constraints', required: true })
  @IsItUUID()
  @IsOptional()
  nBundleid: string;  // Changed to an array of integers

  @ApiProperty({ example: '', description: 'nSectionid must be a number conforming to the specified constraints', required: true })
  @IsItUUID()
  @IsOptional()
  nSectionid: string;  // Changed to an array of integers

  @ApiProperty({ example: '', description: 'nSectionid must be a number conforming to the specified constraints', required: true })
  @IsItUUID()
  nCaseid: string;  // Changed to an array of integers

  @ApiProperty({ example: '', description: 'nDTaskid must be a string conforming to the specified constraints', required: true })
  @IsItUUID()
  @IsOptional()
  nDTaskid: string;  // Changed to an array of integers

  @IsItUUID()
  nMasterid?: string;
}

export class downloadChangeSerialReq {
  @ApiProperty({ example: '', description: 'nBundleid must be a number conforming to the specified constraints', required: true })
  @IsItUUID()
  @IsOptional()
  nBundleid: string;  // Changed to an array of integers

  @ApiProperty({ example: '', description: 'nBundleid must be a number conforming to the specified constraints', required: true })
  @IsItUUID()
  nBundledetailid: string;  // Changed to an array of integers

  @ApiProperty({ example: '', description: 'nBundleid must be a number conforming to the specified constraints', required: true })
  @Transform(({ value }) => parseInt(value), { toClassOnly: true })
  @IsNumber()
  nNIndex: number;  // Changed to an array of integers


  @ApiProperty({ example: '', description: 'nDTaskid must be a number conforming to the specified constraints', required: true })
  @Transform(({ value }) => parseInt(value), { toClassOnly: true })
  @IsNumber()
  nDTaskid: number;  // Changed to an array of integers

  @IsItUUID()
  nMasterid?: string;
}




export class downloadSFileRes {
  nBundleid: string;
  nParentBundleid: string;
  nBundledetailid: string;
  cName: string;
  cTab: string;
  cExhibitno: string;
}
