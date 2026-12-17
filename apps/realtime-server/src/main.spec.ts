import { WsAuthIoAdapter } from '@app/global/utility/ws-auth/ws-auth';
import { refuseHeadRequests } from './middleware/realtime-http-surface';
import { RealtimeIoAdapter, realtimeSocketServerOptions } from './socket/realtime-io.adapter';

// Runs the real bootstrap() in main.ts against a recording stand-in for the Nest app, to pin where
// the HTTP surface guards go: they only work if they are the first handlers on the Express stack,
// i.e. installed straight after NestFactory.create() and before anything else is registered.
// The pipeline spec (middleware/realtime-http-surface.pipeline.spec.ts) proves what they do there.

const mockSteps: string[] = [];
let mockListening: () => void;
const mockListened = new Promise<void>((resolve) => (mockListening = resolve));

const mockApp = {
  use: jest.fn((...handlers: any[]) => { mockSteps.push(`use:${handlers[0]?.name || 'anonymous'}`); }),
  // The static guard reads the controllers' route roots from Nest's ModulesContainer (a Map).
  get: jest.fn((token: any) => (token?.name === 'ModulesContainer'
    ? new Map()
    : { get: (): undefined => undefined, getValue: async (): Promise<null> => null })),
  useWebSocketAdapter: jest.fn((..._adapter: any[]) => { mockSteps.push('useWebSocketAdapter'); }),
  connectMicroservice: jest.fn(() => { mockSteps.push('connectMicroservice'); }),
  startAllMicroservices: jest.fn(async () => { mockSteps.push('startAllMicroservices'); }),
  enableCors: jest.fn(() => { mockSteps.push('enableCors'); }),
  useGlobalPipes: jest.fn(() => { mockSteps.push('useGlobalPipes'); }),
  useGlobalFilters: jest.fn(() => { mockSteps.push('useGlobalFilters'); }),
  init: jest.fn(async () => { mockSteps.push('init'); }),
  listen: jest.fn(async () => { mockSteps.push('listen'); mockListening(); }),
};

jest.mock('dotenv', () => ({ config: jest.fn() }));
// Task 24 fix round 1 (I1): main.ts ensures CASE-ACCESS-CHANGED with the Kafka admin before the consumer starts; no
// broker in a unit test, so the admin is a stub that succeeds (start-up then runs exactly as before).
jest.mock('kafkajs', () => ({
  ...jest.requireActual('kafkajs'),
  Kafka: jest.fn(() => ({ admin: () => ({ connect: async () => undefined, createTopics: async () => true, disconnect: async () => undefined }) })),
}));
jest.mock('./realtime-server.module', () => ({ RealtimeServerModule: class RealtimeServerModule { } }));
jest.mock('@nestjs/swagger', () => ({
  ...jest.requireActual('@nestjs/swagger'),
  SwaggerModule: { createDocument: jest.fn(() => ({})), setup: jest.fn() },
}));
jest.mock('@nestjs/core', () => ({
  ...jest.requireActual('@nestjs/core'),
  NestFactory: { create: jest.fn(async () => { mockSteps.push('create'); return mockApp; }) },
}));

describe('realtime-server bootstrap (main.ts)', () => {
  beforeAll(async () => {
    jest.spyOn(console, 'log').mockImplementation(() => undefined); // kafka options log the brokers
    require('./main');
    await mockListened;
  });

  afterAll(() => jest.restoreAllMocks());

  it('installs the HEAD refusal and the static allowlist guard first, right after NestFactory.create()', () => {
    expect(mockSteps.slice(0, 3)).toEqual(['create', 'use:refuseHeadRequests', 'use:blockNonPublicStaticFiles']);
    expect(mockApp.use.mock.calls[0]).toEqual([refuseHeadRequests]);
    expect(mockApp.use.mock.calls[1]).toHaveLength(1);
  });

  it('registers them before the other middleware and before listen() initialises the app', () => {
    const guard = mockSteps.indexOf('use:blockNonPublicStaticFiles');
    for (const later of ['use:jsonParser', 'use:cookieParser', 'enableCors', 'use:compression', 'listen']) {
      expect(mockSteps.indexOf(later)).toBeGreaterThan(guard);
    }
    expect(mockSteps.filter((s) => s === 'use:refuseHeadRequests' || s === 'use:blockNonPublicStaticFiles')).toHaveLength(2);
  });

  // RT edge spec 5.3 / edge-apply.port.ts item 9: the shared socket.io server (and so the venue boxes'
  // /edge namespace on it) is created with maxHttpBufferSize >= 1 MB and permessage-deflate, by the same
  // adapter that installs the connection-time auth on `/`.
  it('creates the socket.io server through the realtime adapter: ws-auth plus the shared transport options', () => {
    expect(mockSteps.indexOf('useWebSocketAdapter')).toBeGreaterThan(mockSteps.indexOf('use:blockNonPublicStaticFiles'));
    const adapter = mockApp.useWebSocketAdapter.mock.calls[0][0];
    expect(adapter).toBeInstanceOf(RealtimeIoAdapter);
    expect(adapter).toBeInstanceOf(WsAuthIoAdapter);
    // RT_SOCKET_DEFLATE and EDGE_ENABLED are unset in this rig: today's transport, deflate off.
    expect((adapter as any).deflate()).toBe(false);
    expect(realtimeSocketServerOptions({}, (adapter as any).deflate())).toMatchObject({ maxHttpBufferSize: expect.any(Number), perMessageDeflate: false });
    expect(realtimeSocketServerOptions({}, true)).toMatchObject({ perMessageDeflate: { threshold: 1024 } });
  });
});
