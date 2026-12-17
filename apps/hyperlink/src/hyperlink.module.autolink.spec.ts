import { HyperlinkModule } from './hyperlink.module';
import { AutolinkService } from './autolink/autolink.service';
import { AutolinkProcessor } from './autolink/autolink.processor';
import { HyperLinkProcessor } from './processor/hyperlink.processor';
import { HyperLinkIndexProcessor } from './processor/hyperlink.index.processor';

describe('HyperlinkModule (Auto hyperlink v2)', () => {
  const providers: any[] = Reflect.getMetadata('providers', HyperlinkModule);

  it('runs Auto hyperlink v2', () => {
    expect(providers).toEqual(expect.arrayContaining([AutolinkService, AutolinkProcessor]));
  });

  it('no longer runs the 2.0 queue processors (they passed the storage key and secret on the command line)', () => {
    expect(providers).not.toContain(HyperLinkProcessor);
    expect(providers).not.toContain(HyperLinkIndexProcessor);
  });
});
