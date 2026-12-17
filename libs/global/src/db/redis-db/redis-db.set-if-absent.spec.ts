import { RedisDbService } from './redis-db.service';

/** setValueIfAbsent: one `SET key value EX ttl NX`; true only when this call created the key. */
describe('RedisDbService.setValueIfAbsent', () => {
  function serviceWith(answer: 'OK' | null) {
    const redis = { on: jest.fn(), set: jest.fn(async () => answer) };
    return { service: new RedisDbService(redis as any), redis };
  }

  it('creates the key with its expiry in one command and says it did', async () => {
    const { service, redis } = serviceWith('OK');
    await expect(service.setValueIfAbsent('upload-complete/x', '1', 86400)).resolves.toBe(true);
    expect(redis.set).toHaveBeenCalledTimes(1);
    expect(redis.set).toHaveBeenCalledWith('upload-complete/x', '1', 'EX', 86400, 'NX');
  });

  it('says no when the key already exists', async () => {
    const { service } = serviceWith(null);
    await expect(service.setValueIfAbsent('upload-complete/x', '1', 86400)).resolves.toBe(false);
  });
});
