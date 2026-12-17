// kafka-config.factory.ts
import { MicroserviceOptions, Transport } from '@nestjs/microservices';

/** The brokers every Kafka client of the apps uses (KAFKA_HOST). */
export function kafkaBrokers(): string[] {
  return [ process.env.KAFKA_HOST || '103.253.145.78:9092']; // Update with comserver external IP
}

export function createKafkaOptions(groupId: string): MicroserviceOptions {
  const brokers = kafkaBrokers();
  console.log('Kafka brokers:', brokers);
  
  return {
    transport: Transport.KAFKA,
    options: {
      client: {
        brokers: brokers,
      },
      consumer: {
        groupId: groupId,
      },
      producer: {
        allowAutoTopicCreation: true,
        retry: {
          initialRetryTime: 300,
          retries: 10,
        },
      },
    },
  };
}
