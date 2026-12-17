import { NestFactory } from '@nestjs/core';
import { RealtimeServerModule } from './realtime-server.module';
import * as compression from 'compression';
import * as cookieParser from 'cookie-parser';
import * as dotenv from 'dotenv';
import { DocumentBuilder, SwaggerModule } from '@nestjs/swagger';
import { ValidationPipe } from '@nestjs/common';
import { HttpErrorFilter } from '@app/global/middleware/exception';
dotenv.config({ path: `.env.${process.env.NODE_ENV ? process.env.NODE_ENV : 'development'}` });
import { ConfigService } from '@nestjs/config';
import { startKafkaConsumer } from '@app/global/utility/kafka/kafka-topics';
import { CASE_ACCESS_CHANGED_TOPIC } from '@app/global/case-access';
import * as bodyParser from 'body-parser';
import { RedisDbService } from '@app/global/db/redis-db/redis-db.service';
import { wsAuthEnforced } from '@app/global/utility/ws-auth/ws-auth';
import { installHttpSurfaceGuards } from './middleware/realtime-http-surface';
import { RealtimeIoAdapter, socketDeflateEnabled } from './socket/realtime-io.adapter';
import { applyTeamUsersDocs } from '@app/platform-cloud/docs/team-users.docs';
import { applyCodeTableDocs } from '@app/platform-cloud/docs/code-tables.docs';
import { applyCommentsDocs } from '@app/platform-cloud/docs/comments.docs';
import { applyFactsheetDocs } from '@app/platform-cloud/docs/factsheet.docs';


async function bootstrap() {
  const app = await NestFactory.create(RealtimeServerModule);

  // First handlers on the Express stack, ahead of Nest's middleware/routes (registered later, in
  // app.init()): refuse HEAD, which skipped the method-scoped auth middleware while the GET handler
  // still ran, and serve static files only from the allowlist in middleware/realtime-http-surface.ts
  // (PUBLIC_STATIC_PREFIXES: empty since Task 23, which closed /realtime-transcripts/exports/; no
  // ServeStaticModule and no index.html fallback since R4-005). Every path into the assets folder (raw
  // transcripts, exports, uploaded session files, migrations, scripts, ...) answers 404, and so does any
  // unknown route: a JSON 404 that names no path of the server.
  installHttpSurfaceGuards(app);

  // Socket.io connection-time auth (libs/global ws-auth). Installed before anything can create a
  // socket server: gateways are bound in app.init() (from app.listen below); the Kafka hybrid
  // microservice is created already-initialised, so it never binds gateways itself.
  // WS_AUTH_ENFORCE unset/false = transition (credential-less sockets allowed as 'anonymous').
  // The adapter also creates the ONE socket.io server with maxHttpBufferSize >= 1 MB and
  // permessage-deflate (RT edge spec 5.3): the venue boxes' /edge namespace (io.of('/edge'),
  // created outside Nest) shares it. Deflate is on only with EDGE_ENABLED (RT_SOCKET_DEFLATE overrides).
  // socket/realtime-io.adapter.ts.
  const wsConfig = app.get(ConfigService);
  const wsRedis = app.get(RedisDbService);
  app.useWebSocketAdapter(new RealtimeIoAdapter(
    app,
    () => ({
      jwtSecret: wsConfig.get('JWT_SECRET'),
      serviceKey: wsConfig.get('REALTIME_SERVICE_KEY'),
      getValue: (key: string) => wsRedis.getValue(key),
    }),
    () => wsAuthEnforced(wsConfig),
    () => socketDeflateEnabled(wsConfig.get('RT_SOCKET_DEFLATE'), wsConfig.get('EDGE_ENABLED')),
  ));

  // Increase the JSON payload size limit
  app.use(bodyParser.json({ limit: '50mb' })); // Set the limit according to your needs
  app.use(bodyParser.urlencoded({ limit: '50mb', extended: true })); // For URL-encoded bodies

  // Task 24 fix round 1 (I1): a missing CASE-ACCESS-CHANGED topic must not stop start-up.
  await startKafkaConsumer(app, 'realtime-group', [CASE_ACCESS_CHANGED_TOPIC]);
  app.use(cookieParser());

  // Enable CORS
  app.enableCors({
    origin: true,
    methods: 'GET,HEAD,PUT,PATCH,POST,DELETE,OPTIONS',
    allowedHeaders: 'Content-Type, Accept, Authorization, X-QFact-Worksheet',
    credentials: true,
  });

  // Enable compression middleware
  app.use(compression());
  
  const config = new DocumentBuilder()
    .setTitle('Etabella realtime server')
    .setDescription('API description')
    // .addServer(process.env.NODE_ENV === 'production' ? '/realtimeapi' : '')
    .setVersion('1.0')
    // .addTag('Alpha')
    // .addBearerAuth(
    //   { type: 'http', scheme: 'bearer', bearerFormat: 'JWT' },
    //   'JWT', // This is the name used to reference the Security Scheme in the Swagger UI.
    // )
    .build();

  // Swagger docs of the shared DTOs this host mounts (factsheet/teamusers, factsheet/*): the shared classes carry
  // none (D9a).
  applyTeamUsersDocs();
  applyFactsheetDocs();
  applyCodeTableDocs('realtime');
  applyCommentsDocs();
  const document = SwaggerModule.createDocument(app, config);
  SwaggerModule.setup('swagger', app, document);

  app.useGlobalPipes(new ValidationPipe({
    whitelist: true, // Strip out properties that do not have any decorators
    forbidNonWhitelisted: true, // Throw an error when non-whitelisted values are provided
    transform: true, // Automatically transform payloads to be objects typed according to their DTO classes
  }));
  
  app.useGlobalFilters(new HttpErrorFilter());

  // Access the ConfigService from the app's container
  const configService = app.get(ConfigService);
  
  await app.listen(configService.get('PORT_REALTIME_SERVERAPI'));
  
}
bootstrap();