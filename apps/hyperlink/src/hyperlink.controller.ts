import { Body, Controller, Get, GoneException, Post, Query, UseInterceptors, UsePipes, ValidationPipe } from '@nestjs/common';
import { HyperlinkService } from './hyperlink.service';
import { ApiBearerAuth, ApiTags } from '@nestjs/swagger';
import { GeneratehyperlinkService } from './services/generatehyperlink/generatehyperlink.service';
import { gethyperlinkReq, hyperlinkReq } from './interfaces/hyperlink.interface';
import { LogInterceptor } from '@app/global/interceptor/log.interceptor';
import { ApiId } from '@app/global/decorator/apiid';
import { AutolinkService } from './autolink/autolink.service';
import { autolinkStartReq } from './autolink/autolink.interface';

/** The 2.0 start routes are replaced by autolink/start (plan auto-hyperlink-2026-12-15, phase B). */
export const HYPERLINK_ROUTE_GONE = 'This way of starting auto hyperlink has been replaced. Use Auto hyperlink on the Documents page.';

@ApiBearerAuth('JWT')
@ApiTags('hyperlink')
@Controller()
export class HyperlinkController {
  constructor(private readonly hyperlinkService: HyperlinkService,private genHyper:GeneratehyperlinkService, private readonly autolink: AutolinkService) {}

  @Post('starthyperlink')
  @UseInterceptors(LogInterceptor)
  @ApiId(24)
  async hyperlinkFiles(@Body() body: hyperlinkReq): Promise<any> {
      throw new GoneException(HYPERLINK_ROUTE_GONE);
  }

  // P8: the Kafka entry 'hyperlink-index-responce' that started an index run without a sign-in is removed.

  @Post('autolink/start')
  @UseInterceptors(LogInterceptor)
  @ApiId(24)
  async autolinkStart(@Body() body: autolinkStartReq): Promise<any> {
      return await this.autolink.start(body);
  }


  @Post('indexhyperlink')
  @UseInterceptors(LogInterceptor)
  @ApiId(24)
  async indexHyperlink(@Body() body: hyperlinkReq): Promise<any> {
      throw new GoneException(HYPERLINK_ROUTE_GONE);
  }




  @Post('deephyperlink')
  @UseInterceptors(LogInterceptor)
  @ApiId(24)
  async deepHyperlink(@Body() body: hyperlinkReq): Promise<any> {
      throw new GoneException(HYPERLINK_ROUTE_GONE);
  }


  @Get('hyperlinks')
  @UsePipes(new ValidationPipe({ transform: true }))
  async getCaseList(@Query() query: gethyperlinkReq): Promise<any> {
      return await this.genHyper.getHyperLinkProgress(query);
  }




}
