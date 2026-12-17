import { ForbiddenException } from '@nestjs/common';
import { plainToInstance } from 'class-transformer';
import { validate } from 'class-validator';

import { BundleCreationController } from '../../controllers/bundle/bundle-creation.controller';
import { paginationOverviewReq } from '../../interfaces/bundle.management';
import { BundleCreationService } from './bundle-creation.service';

/**
 * GET bundles-creations/paginationoverview (Admin > Case > Documents, pagination Phase 1, 2026-12-07): how many PDFs of
 * a section are numbered, not numbered, without a tab. Read only (et_admin_pagination_overview); super admin or Case
 * Admin of the case only.
 */
const CASE = '6c3da821-9d87-4d9b-95c3-1c6e870d07fb';
const SECTION = '1e9becd0-c419-4fba-a0b6-cd0b438c8cbd';
const USER = '7c987b4c-8228-4254-b6ed-d265be6ffa23';

async function errorsOf(plain: Record<string, unknown>): Promise<string[]> {
  const dto = plainToInstance(paginationOverviewReq, plain);
  const errors = await validate(dto, { whitelist: true, forbidNonWhitelisted: true });
  return errors.flatMap(e => Object.keys(e.constraints ?? {}).map(k => `${e.property}:${k}`));
}

describe('GET bundles-creations/paginationoverview — request', () => {
  it('accepts a case and a section (and the user id the JWT middleware adds)', async () => {
    expect(await errorsOf({ nCaseid: CASE, nSectionid: SECTION, nMasterid: USER })).toEqual([]);
  });

  it('refuses a missing or broken id, and any other field', async () => {
    expect((await errorsOf({ nSectionid: SECTION })).some(e => e.startsWith('nCaseid'))).toBe(true);
    expect((await errorsOf({ nCaseid: CASE, nSectionid: 'x' })).some(e => e.startsWith('nSectionid'))).toBe(true);
    expect((await errorsOf({ nCaseid: CASE, nSectionid: SECTION, nBundleid: SECTION })).length).toBeGreaterThan(0);
  });
});

describe('BundleCreationService.paginationOverview', () => {
  let db: { executeRef: jest.Mock; rowQuery: jest.Mock };
  let service: BundleCreationService;
  const figures = { msg: 1, nPdf: 5, nNumbered: 1, nUnnumbered: 4, nNoTab: 1, nReady: 3, nNoPages: 1 };

  beforeEach(() => {
    db = {
      executeRef: jest.fn().mockResolvedValue({ success: true, data: [[figures]] }),
      rowQuery: jest.fn().mockResolvedValue({ success: true, data: [] }),
    };
    service = new BundleCreationService(db as never, {} as never, {} as never, {} as never, {} as never);
  });

  it('refuses a user who is neither a super admin nor an admin of the case, without asking the database for figures', async () => {
    await expect(service.paginationOverview({ nCaseid: CASE, nSectionid: SECTION, nMasterid: USER }, false)).rejects.toBeInstanceOf(ForbiddenException);
    expect(db.executeRef).not.toHaveBeenCalled();
  });

  it('gives the figures to a Case Admin of the case, passing exactly the three ids', async () => {
    db.rowQuery.mockResolvedValue({ success: true, data: [{ '?column?': 1 }] });
    await expect(service.paginationOverview({ nCaseid: CASE, nSectionid: SECTION, nMasterid: USER }, false)).resolves.toEqual(figures);
    expect(db.executeRef).toHaveBeenCalledWith('admin_pagination_overview', { nCaseid: CASE, nSectionid: SECTION, nMasterid: USER });
  });

  it('gives the figures to a super admin', async () => {
    await expect(service.paginationOverview({ nCaseid: CASE, nSectionid: SECTION, nMasterid: USER }, true)).resolves.toEqual(figures);
    expect(db.rowQuery).not.toHaveBeenCalled();
  });

  it('passes a refusal of the database on, and a failure as msg -1', async () => {
    db.executeRef.mockResolvedValueOnce({ success: true, data: [[{ msg: -1, value: 'Section not found in this case' }]] });
    await expect(service.paginationOverview({ nCaseid: CASE, nSectionid: SECTION, nMasterid: USER }, true)).resolves.toEqual({ msg: -1, value: 'Section not found in this case' });
    db.executeRef.mockResolvedValueOnce({ success: false, error: 'boom' });
    await expect(service.paginationOverview({ nCaseid: CASE, nSectionid: SECTION, nMasterid: USER }, true)).resolves.toMatchObject({ msg: -1 });
  });
});

describe('BundleCreationController paginationoverview', () => {
  it('passes the super-admin flag the JWT middleware set', async () => {
    const service = { paginationOverview: jest.fn().mockResolvedValue({ msg: 1 }) };
    const controller = new BundleCreationController(service as never, {} as never);
    const query = { nCaseid: CASE, nSectionid: SECTION, nMasterid: USER } as never;
    await controller.paginationOverview(query, { isAdmin: true } as never);
    expect(service.paginationOverview).toHaveBeenCalledWith(query, true);
    await controller.paginationOverview(query, {} as never);
    expect(service.paginationOverview).toHaveBeenLastCalledWith(query, false);
  });
});
