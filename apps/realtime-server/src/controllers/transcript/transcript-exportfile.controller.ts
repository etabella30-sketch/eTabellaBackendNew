import { Controller, Get, Query, Req, Res } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import type { Request, Response } from 'express';
import { CaseAccessGateService } from '@app/global/case-access';
import { DbService } from '@app/global/db/pg/db.service';
import { DwdpathReq } from '../../interfaces/Transcript.interface';
import type { RealtimeRequest } from '../../middleware/realtime-auth.middleware';
import {
  assertCallerCanDownloadExport,
  exportsDirOf,
  INVALID_EXPORT_PATH,
  parseExportFileName,
  sendExportFile,
} from '../../services/export/export-file-access';

/**
 * Task 23: GET transcript/exportfile?cPath=t_<cTransid>_<user>.pdf, the authenticated replacement for the public
 * /realtime-transcripts/exports/<path> URL of the transcript export (POST transcript/annothighlightexport returns the
 * name as `path`). The rule is in services/export/export-file-access.ts. Mounted by RealtimeServerModule behind
 * RealtimeAuthMiddleware (a separate controller so TranscriptController and its module keep their dependencies).
 */
@ApiBearerAuth('JWT')
@ApiTags('transcript')
@Controller('transcript')
export class TranscriptExportFileController {
  constructor(
    private readonly db: DbService,
    private readonly config: ConfigService,
    private readonly gate: CaseAccessGateService,
  ) {}

  @Get('exportfile')
  async exportFile(@Query() query: DwdpathReq, @Req() req: Request, @Res() res: Response): Promise<void> {
    // A plain t_<uuid>_<uuid>.pdf name only: no folder, no traversal, nothing encoded (400 before any look-up).
    const file = parseExportFileName(query?.cPath);
    if (!file) {
      res.status(400).send({ ...INVALID_EXPORT_PATH });
      return;
    }
    // The token user (never query.nMasterid), checked on every request; the file is opened only after this.
    await assertCallerCanDownloadExport(this.db, this.gate, (req as RealtimeRequest).user, file);
    await sendExportFile(res, exportsDirOf(this.config.get('ASSETS')), file.name);
  }
}
