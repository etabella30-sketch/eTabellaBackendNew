import { ApiProperty } from "@nestjs/swagger";
import { Transform, Type } from "class-transformer";
import { IsBoolean, IsIn, IsInt, IsUUID, IsNumber, IsObject, IsOptional, IsString, Matches, Max, Min, ValidateNested, isNumber } from 'class-validator';
import { IsItUUID } from "@app/global/decorator/is-uuid-nullable.decorator";


export class jPaginationobj {
    @ApiProperty({ example: '#fff', description: 'Background color' })
    @IsString()
    bc: string;

    @ApiProperty({ example: '#000', description: 'Font color' })
    @IsString()
    fc: string;

    @ApiProperty({ example: '16', description: 'Font size' })
    @IsString()
    fs: string;

    @ApiProperty({ example: 'arial', description: 'Font type' })
    @IsString()
    ft: string;

    @ApiProperty({ example: false, description: 'Hide pagination' })
    @IsBoolean()
    isHide: boolean;

    @ApiProperty({ example: 'BR', description: 'Position of pagination' })
    @IsString()
    position: string;
}



export class getpaginationReq {
    @ApiProperty({ example: "a1b2c3d4-e5f6-7890-abcd-1234567890ab", description: '' })
    @IsItUUID()
    nCaseid: string;

    @ApiProperty({ example: "a1b2c3d4-e5f6-7890-abcd-1234567890ab", description: '', required: false })
    @IsItUUID()
    @IsOptional()
    nPtaskid?: string;

    @IsItUUID()
    nMasterid?: string;
}


export class paginationReq {
    @ApiProperty({ example: "a1b2c3d4-e5f6-7890-abcd-1234567890ab", description: '' })
    @IsOptional()
    @IsItUUID()
    nSectionid: string;

    @ApiProperty({ example: "a1b2c3d4-e5f6-7890-abcd-1234567890ab", description: '' })
    @IsOptional()
    @IsItUUID()
    nBundleid: string;

    @ApiProperty({ example: "a1b2c3d4-e5f6-7890-abcd-1234567890ab", description: '', required: true })
    @IsOptional()
    @IsItUUID()
    nBundledetailid: string;

    @ApiProperty({ example: '1-1', description: '', required: false })
    @IsString()
    @IsOptional()
    cRefpage: String;

    @ApiProperty({ example: { "bc": "#fff", "fc": "#000", "fs": "16", "ft": "arial", "isHide": false, "position": "BR" }, description: '', required: false })
    @IsObject()
    jPagination: object;

    @ApiProperty({ example: false, description: 'is apply to all', required: false })
    @IsBoolean()
    bApplyall: boolean;

    @ApiProperty({ example: false, description: 'is cover page', required: false })
    @IsBoolean()
    bPagedefault: boolean;
    
    @ApiProperty({ example: false, description: 'is cover page', required: false })
    @IsBoolean()
    @IsOptional()
    bIslater: boolean;
    
    @ApiProperty({ example: '1-1', description: '', required: false })
    @IsString()
    @IsOptional()
    cStartPrefix: String;

    @IsItUUID()
    nMasterid?: string;
}


export class paginationFileReq {
    @ApiProperty({ example: "a1b2c3d4-e5f6-7890-abcd-1234567890ab", description: '' })
    @IsOptional()
    @IsItUUID()
    nSectionid: string;

    @ApiProperty({ example: "a1b2c3d4-e5f6-7890-abcd-1234567890ab", description: '' })
    @IsItUUID()
    nCaseid: string;

    @IsItUUID()
    nMasterid?: string;
}


/** Stamp style of a whole-section run: only what the Pagination dialog sends, each value checked. */
export class sectionStyle {
    @ApiProperty({ example: '16', description: 'Text size, points (4 to 96)' })
    @Matches(/^(?:[4-9]|[1-8][0-9]|9[0-6])$/)
    fs: string;

    @ApiProperty({ example: 'helv', description: 'Font (built-in code, or a 2.0 name such as arial)' })
    @Matches(/^[A-Za-z][A-Za-z -]{0,29}$/)
    ft: string;

    @ApiProperty({ example: '#000', description: 'Text colour' })
    @Matches(/^#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$/)
    fc: string;

    @ApiProperty({ example: '#fff', description: 'Box colour; #rrggbb00 for no box' })
    @Matches(/^(?:#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})|transparent)$/)
    bc: string;

    @ApiProperty({ example: '#ffffff00', description: 'Border colour; #rrggbb00 for none' })
    @Matches(/^(?:#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})|transparent)$/)
    cb: string;

    @ApiProperty({ example: 'BR', description: 'Corner' })
    @IsIn(['TL', 'TR', 'BL', 'BR'])
    position: string;

    @ApiProperty({ example: false, description: 'Paginate without showing the stamp' })
    @IsBoolean()
    isHide: boolean;

    // ---- what the stamp shows (redesigned dialog, 2026-12-15); none of these = tab reference only, as before ----
    @ApiProperty({ example: 'tab', required: false, description: 'tab: tab reference; exhibit: exhibit number; both' })
    @IsOptional()
    @IsIn(['tab', 'exhibit', 'both'])
    label?: string;

    @ApiProperty({ example: 'separate', required: false, description: 'Both: separate corners, one line, or two lines' })
    @IsOptional()
    @IsIn(['separate', 'single', 'stack'])
    layout?: string;

    @ApiProperty({ example: 'TR', required: false, description: 'Corner of the exhibit number (separate layout)' })
    @IsOptional()
    @IsIn(['TL', 'TR', 'BL', 'BR'])
    exPosition?: string;

    @ApiProperty({ example: '14', required: false, description: 'Exhibit number size, points (6 to 72)' })
    @IsOptional()
    @Matches(/^(?:[6-9]|[1-6][0-9]|7[0-2])$/)
    exFs?: string;

    @ApiProperty({ example: false, required: false, description: 'Also the page number after the exhibit number' })
    @IsOptional()
    @IsBoolean()
    exPage?: boolean;

    @ApiProperty({ example: true, required: false, description: 'Wrap a long reference onto more lines (at most 3)' })
    @IsOptional()
    @IsBoolean()
    wrap?: boolean;

    @ApiProperty({ example: true, required: false, description: 'Make the text smaller when a reference does not fit' })
    @IsOptional()
    @IsBoolean()
    shrink?: boolean;

    @ApiProperty({ example: '10', required: false, description: 'Smallest size when shrinking, points (6 to 72)' })
    @IsOptional()
    @Matches(/^(?:[6-9]|[1-6][0-9]|7[0-2])$/)
    minFs?: string;
}

/** POST paginationdata/paginationSection: every PDF of a section with the Pagination dialog's settings. */
export class paginationSectionReq {
    @ApiProperty({ example: "a1b2c3d4-e5f6-7890-abcd-1234567890ab" })
    @IsUUID('all')
    nCaseid: string;

    @ApiProperty({ example: "a1b2c3d4-e5f6-7890-abcd-1234567890ab" })
    @IsUUID('all')
    nSectionid: string;

    @ApiProperty({ type: sectionStyle })
    @IsObject()
    @ValidateNested()
    @Type(() => sectionStyle)
    jPagination: sectionStyle;

    @ApiProperty({ example: true, description: 'Every file its own pages (1 to its last page); false: one continuous run from nStart' })
    @IsBoolean()
    bOwnpages: boolean;

    @ApiProperty({ example: 1, required: false, description: 'First number of a continuous run' })
    @IsOptional()
    @IsInt()
    @Min(1)
    @Max(1000000)
    nStart?: number;

    @ApiProperty({ example: false, description: 'Also the files that already have pagination (a continuous run always includes them)' })
    @IsBoolean()
    bIncludenumbered: boolean;

    @IsOptional()
    @IsItUUID()
    nMasterid?: string;
}

export class paginationRes {
    msg?: number;
    value?: string;
    error?: any;
    data?: any;
}




export interface getpaginationRes {
    msg?: number;
    value?: string;
    error?: any;
    total_prog?: number;
    comp_progres?: number;
    nPtaskid?: string;
    nCaseid?: string;
    cStatus?: string;
    jIds?: string[];
}


export class stoppaginationReq {
    @ApiProperty({ example: "a1b2c3d4-e5f6-7890-abcd-1234567890ab", description: '' })
    @IsItUUID()
    nPtaskid: string;

    @IsItUUID()
    nMasterid?: string;
}


