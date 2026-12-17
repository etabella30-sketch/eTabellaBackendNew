/**
 * Task 24 fix round 1 (I1): a Kafka topic an app consumes that the broker does not host yet can stop the app's start
 * (kafkajs rejects the subscribe with "This server does not host this topic-partition" and bootstrap never reaches
 * listen(); seen with CASE-ACCESS-CHANGED in Task 24 Part C). The apps name the topics that must not gate start-up and
 * startKafkaConsumer creates them (if they are not there) with the Kafka admin before the consumer subscribes. When that
 * fails or takes too long it logs one line and starts anyway: for CASE-ACCESS-CHANGED the 60 s re-check is the
 * guarantee and the topic only a hint. Start-up for every other topic is unchanged (connectMicroservice +
 * startAllMicroservices exactly as before). kafka-init (docker/docker-compose.yml) still pre-creates every topic.
 */
import { Kafka } from 'kafkajs';
import { createKafkaOptions, kafkaBrokers } from './kafka.config';

/** The part of the kafkajs admin client used here. */
export interface TopicAdmin {
  connect(): Promise<void>;
  createTopics(options: { topics: Array<{ topic: string; numPartitions?: number }>; waitForLeaders?: boolean; timeout?: number }): Promise<boolean>;
  disconnect(): Promise<void>;
}

export interface EnsureTopicsOptions {
  /** Makes the admin client (default: kafkajs on the app's brokers). */
  admin?: () => TopicAdmin;
  /** One line when the topics could not be ensured (default: console.warn). */
  log?: (message: string) => void;
  /** Give up after this long (default 15 s). */
  timeoutMs?: number;
}

/** Partitions of a topic made here: kafka-init's number. */
const PARTITIONS = 3;

function defaultAdmin(): TopicAdmin {
  return new Kafka({ clientId: 'topic-ensure', brokers: kafkaBrokers() }).admin();
}

/**
 * Creates each of `topics` the broker does not have (3 partitions, waits for leaders). True when they all exist
 * afterwards, false when that could not be done (logged once). Never throws.
 */
export async function ensureKafkaTopics(topics: readonly string[], options: EnsureTopicsOptions = {}): Promise<boolean> {
  if (!topics.length) return true;
  const log = options.log ?? ((message: string) => console.warn(message));
  const timeoutMs = options.timeoutMs ?? 15_000;
  let admin: TopicAdmin | undefined;
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    admin = (options.admin ?? defaultAdmin)();
    const work = (async () => {
      await admin!.connect();
      await admin!.createTopics({ topics: topics.map((topic) => ({ topic, numPartitions: PARTITIONS })), waitForLeaders: true, timeout: timeoutMs });
    })();
    work.catch(() => undefined); // a late failure after the time-out is not unhandled
    const timeout = new Promise<never>((_, reject) => { timer = setTimeout(() => reject(new Error(`timed out after ${timeoutMs} ms`)), timeoutMs); });
    await Promise.race([work, timeout]);
    return true;
  } catch (error) {
    log(`[kafka] could not ensure topic(s) ${topics.join(', ')}: ${(error as Error)?.message ?? error}; starting anyway`);
    return false;
  } finally {
    if (timer) clearTimeout(timer);
    try { await admin?.disconnect(); } catch { /* nothing to do */ }
  }
}

/** A Nest app's Kafka hybrid start, as main.ts did it, after ensuring `ensureTopics`. */
export async function startKafkaConsumer(
  app: { connectMicroservice(options: unknown): unknown; startAllMicroservices(): Promise<unknown> },
  groupId: string,
  ensureTopics: readonly string[],
  options: EnsureTopicsOptions = {},
): Promise<void> {
  await ensureKafkaTopics(ensureTopics, options);
  app.connectMicroservice(createKafkaOptions(groupId));
  await app.startAllMicroservices();
}
