import { CASE_ACCESS_CHANGED_TOPIC } from '../../case-access/case-access-changed';
import { ensureKafkaTopics, startKafkaConsumer, TopicAdmin } from './kafka-topics';

/*
 * Task 24 fix round 1 (I1): a missing hint topic must not stop socket-app or realtime-server from starting. The apps
 * create CASE-ACCESS-CHANGED (if it is not there) with the Kafka admin before their consumer subscribes; when that
 * fails they log it and start anyway (the 60 s re-check is the guarantee, the topic only a hint). Nothing else about
 * start-up changes: the consumer is connected and started exactly as before.
 *
 * The broker is a fake that behaves like the one in Task 24 Part C: subscribing to a topic it does not host rejects
 * with "This server does not host this topic-partition".
 */

function broker(existing: string[] = ['LOGIN-VERIFY']) {
  const topics = new Set(existing);
  const log: string[] = [];
  const admin = (over: Partial<TopicAdmin> = {}): TopicAdmin => ({
    connect: jest.fn(async () => { log.push('admin.connect'); }),
    createTopics: jest.fn(async ({ topics: wanted }) => {
      log.push(`admin.create ${wanted.map((t) => t.topic).join(',')}`);
      let created = false;
      for (const t of wanted) if (!topics.has(t.topic)) { topics.add(t.topic); created = true; }
      return created;
    }),
    disconnect: jest.fn(async () => { log.push('admin.disconnect'); }),
    ...over,
  });
  /** A Nest app whose Kafka consumer subscribes to `subscribes` when the microservices start. */
  const app = (subscribes: string[]) => ({
    connectMicroservice: jest.fn(() => { log.push('connectMicroservice'); }),
    startAllMicroservices: jest.fn(async () => {
      log.push('startAllMicroservices');
      const missing = subscribes.filter((t) => !topics.has(t));
      if (missing.length) throw new Error('This server does not host this topic-partition');
    }),
  });
  return { topics, log, admin, app };
}

describe('ensureKafkaTopics', () => {
  it('creates a missing topic (3 partitions, waits for leaders) and disconnects; true', async () => {
    const b = broker();
    const admin = b.admin();
    await expect(ensureKafkaTopics([CASE_ACCESS_CHANGED_TOPIC], { admin: () => admin, log: () => undefined })).resolves.toBe(true);
    expect(admin.createTopics).toHaveBeenCalledWith(expect.objectContaining({
      topics: [{ topic: 'CASE-ACCESS-CHANGED', numPartitions: 3 }], waitForLeaders: true,
    }));
    expect(b.topics.has('CASE-ACCESS-CHANGED')).toBe(true);
    expect(b.log).toEqual(['admin.connect', 'admin.create CASE-ACCESS-CHANGED', 'admin.disconnect']);
  });

  it('a topic that exists already: true, nothing else happens', async () => {
    const b = broker(['CASE-ACCESS-CHANGED']);
    await expect(ensureKafkaTopics([CASE_ACCESS_CHANGED_TOPIC], { admin: () => b.admin(), log: () => undefined })).resolves.toBe(true);
    expect(b.topics.size).toBe(1);
  });

  it('never throws: an admin that cannot connect, cannot create, or hangs gives false with one log line, and is disconnected', async () => {
    const lines: string[] = [];
    const log = (m: string) => lines.push(m);
    const b = broker();
    const refused = b.admin({ connect: jest.fn(async () => { throw new Error('ECONNREFUSED'); }) });
    await expect(ensureKafkaTopics(['X'], { admin: () => refused, log })).resolves.toBe(false);
    const denied = b.admin({ createTopics: jest.fn(async () => { throw new Error('TOPIC_AUTHORIZATION_FAILED'); }) });
    await expect(ensureKafkaTopics(['X'], { admin: () => denied, log })).resolves.toBe(false);
    expect(denied.disconnect).toHaveBeenCalled();
    const hung = b.admin({ createTopics: jest.fn(() => new Promise<boolean>(() => undefined)) });
    await expect(ensureKafkaTopics(['X'], { admin: () => hung, log, timeoutMs: 50 })).resolves.toBe(false);
    const broken = () => { throw new Error('no kafkajs'); };
    await expect(ensureKafkaTopics(['X'], { admin: broken, log })).resolves.toBe(false);
    expect(lines).toHaveLength(4);
    expect(lines.every((l) => l.includes('X') && /keep(s|ing) going|starting anyway/i.test(l))).toBe(true);
  });

  it('nothing to ensure: no admin at all', async () => {
    const factory = jest.fn();
    await expect(ensureKafkaTopics([], { admin: factory })).resolves.toBe(true);
    expect(factory).not.toHaveBeenCalled();
  });
});

describe('startKafkaConsumer: boots with the topic absent', () => {
  it('the topic is created before the consumer subscribes, so start-up succeeds on a broker that lacked it', async () => {
    const b = broker();
    const app = b.app(['LOGIN-VERIFY', 'CASE-ACCESS-CHANGED']);
    await expect(startKafkaConsumer(app, 'socket-group', [CASE_ACCESS_CHANGED_TOPIC], { admin: () => b.admin(), log: () => undefined })).resolves.toBeUndefined();
    expect(b.log).toEqual(['admin.connect', 'admin.create CASE-ACCESS-CHANGED', 'admin.disconnect', 'connectMicroservice', 'startAllMicroservices']);
    expect(app.connectMicroservice).toHaveBeenCalledWith(expect.objectContaining({ options: expect.objectContaining({ consumer: { groupId: 'socket-group' } }) }));
  });

  it('without the ensure step the same broker refuses the start (the Part C failure this fixes)', async () => {
    const b = broker();
    const app = b.app(['LOGIN-VERIFY', 'CASE-ACCESS-CHANGED']);
    await expect(startKafkaConsumer(app, 'socket-group', [], { admin: () => b.admin(), log: () => undefined })).rejects.toThrow('does not host this topic-partition');
  });

  it('an admin failure is logged and start-up goes on unchanged (the other topics behave exactly as before)', async () => {
    const b = broker(['LOGIN-VERIFY', 'CASE-ACCESS-CHANGED']);
    const app = b.app(['LOGIN-VERIFY', 'CASE-ACCESS-CHANGED']);
    const lines: string[] = [];
    await expect(startKafkaConsumer(app, 'realtime-group', [CASE_ACCESS_CHANGED_TOPIC], {
      admin: () => b.admin({ connect: jest.fn(async () => { throw new Error('ECONNREFUSED'); }) }), log: (m) => lines.push(m),
    })).resolves.toBeUndefined();
    expect(lines).toHaveLength(1);
    expect(app.startAllMicroservices).toHaveBeenCalledTimes(1);
  });
});
