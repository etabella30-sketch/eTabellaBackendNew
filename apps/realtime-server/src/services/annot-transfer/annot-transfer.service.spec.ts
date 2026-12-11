import { isolatedSmokeMocker } from '@app/global/testing/isolated-smoke-mocker';
import { Test, TestingModule } from '@nestjs/testing';
import { AnnotTransferService } from './annot-transfer.service';

describe('AnnotTransferService', () => {
  let service: AnnotTransferService;

  beforeEach(async () => {
    const module: TestingModule = await Test.createTestingModule({
      providers: [AnnotTransferService],
    }).useMocker(isolatedSmokeMocker).compile();

    service = module.get<AnnotTransferService>(AnnotTransferService);
  });

  it('should be defined', () => {
    expect(service).toBeDefined();
  });
});

describe('AnnotTransferService.notifyTransferComplete room (task 14 H2)', () => {
  const SES = 'abcdef12-3456-4abc-8def-abcdef123456';
  function make() {
    const emitted: Array<{ room: string; event: string; payload: unknown }> = [];
    const logService = { info: jest.fn(), error: jest.fn() };
    const service = new AnnotTransferService({ get: jest.fn() } as any, logService as any);
    service.server = { to: jest.fn((room: string) => ({ emit: (event: string, payload: unknown) => emitted.push({ room, event, payload }) })) };
    return { service, emitted };
  }

  it('an upper- or mixed-case session id from the request emits to S + the lower-case id', () => {
    const { service, emitted } = make();
    service.notifyTransferComplete(SES.toUpperCase());
    service.notifyTransferComplete('AbCdEf12-3456-4aBc-8DeF-aBcDeF123456');
    expect(emitted.map(e => e.room)).toEqual([`S${SES}`, `S${SES}`]);
    expect(emitted[0]).toEqual({ room: `S${SES}`, event: 'realtime-events', payload: { type: 'SD', nSesid: SES.toUpperCase() } });
  });

  it('an id that is not a UUID keeps today\'s room and does not throw', () => {
    const { service, emitted } = make();
    expect(() => service.notifyTransferComplete('Not-A-Uuid')).not.toThrow();
    expect(emitted.map(e => e.room)).toEqual(['SNot-A-Uuid']);
  });
});
