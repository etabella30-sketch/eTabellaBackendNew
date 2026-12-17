import 'reflect-metadata';

// No server is contacted: Redis, Bull and Kafka are replaced, the Postgres pool connects only on a query.
jest.mock('ioredis', () => {
  const { EventEmitter } = require('events');
  class FakeRedis extends EventEmitter {
    status = 'ready';
    async quit() { return 'OK'; }
    disconnect() { /* nothing open */ }
  }
  return { __esModule: true, default: FakeRedis, Redis: FakeRedis, Cluster: FakeRedis };
});
jest.mock('bull', () => {
  const Queue = jest.fn().mockImplementation(() => ({ on: jest.fn(), process: jest.fn(), close: jest.fn() }));
  return Object.assign(Queue, { default: Queue });
});

import { Test } from '@nestjs/testing';
import { collectRouteInventory } from '@app/global/utility/http-surface/route-inventory';
import { GenerateindexController } from './controllers/generateindex/generateindex.controller';
import { IndexModule } from './indexapi.module';

describe('IndexModule without the legacy batch-file module', () => {
  it('serves no /batch route', () => {
    expect(collectRouteInventory(IndexModule).filter((route) => / \/batch(\/|$)/.test(route))).toEqual([]);
  });

  it('still resolves every provider it needs', async () => {
    const moduleRef = await Test.createTestingModule({ imports: [IndexModule] }).compile();
    expect(moduleRef.get(GenerateindexController, { strict: false })).toBeDefined();
  }, 60000);
});
