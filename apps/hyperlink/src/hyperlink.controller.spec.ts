import { GoneException } from '@nestjs/common';
import { HyperlinkController, HYPERLINK_ROUTE_GONE } from './hyperlink.controller';
import { HyperlinkService } from './hyperlink.service';
import { GeneratehyperlinkService } from './services/generatehyperlink/generatehyperlink.service';
import { AutolinkService } from './autolink/autolink.service';

describe('HyperlinkController', () => {
  const generator = { starthyperlink: jest.fn(), getHyperLinkProgress: jest.fn().mockResolvedValue({ msg: 1 }) };
  const autolink = { start: jest.fn().mockResolvedValue({ msg: 1, value: 'Auto hyperlink started.' }) };
  const controller = new HyperlinkController({} as HyperlinkService, generator as unknown as GeneratehyperlinkService,
    autolink as unknown as AutolinkService);

  // Plan auto-hyperlink-2026-12-15 phase B (owner: "Go ahead with A + B"): the 2.0 start routes are replaced by
  // autolink/start. They used to queue the old job (which passed the storage key and secret on the command line).
  it.each(['hyperlinkFiles', 'indexHyperlink', 'deepHyperlink'])('%s answers 410 Gone and queues nothing', async (m) => {
    await expect((controller as any)[m]({ nSectionid: 's' })).rejects.toThrow(GoneException);
    await expect((controller as any)[m]({ nSectionid: 's' })).rejects.toThrow(HYPERLINK_ROUTE_GONE);
    expect(generator.starthyperlink).not.toHaveBeenCalled();
  });

  it('autolink/start passes the request to AutolinkService', async () => {
    const body = { nCaseid: 'c', nSectionid: 's', nMasterid: 'u' } as never;
    await expect(controller.autolinkStart(body)).resolves.toEqual({ msg: 1, value: 'Auto hyperlink started.' });
    expect(autolink.start).toHaveBeenCalledWith(body);
  });

  it('has no Kafka entry that starts a run without a sign-in (P8)', () => {
    expect((controller as any).handeAuth2).toBeUndefined();
    const proto = Object.getPrototypeOf(controller);
    const patterns = Object.getOwnPropertyNames(proto).filter(k => Reflect.getMetadata('microservices:pattern', proto[k]));
    expect(patterns).toEqual([]);
  });

  it('the progress list is unchanged', async () => {
    await expect(controller.getCaseList({ nCaseid: 'c' } as never)).resolves.toEqual({ msg: 1 });
  });
});
