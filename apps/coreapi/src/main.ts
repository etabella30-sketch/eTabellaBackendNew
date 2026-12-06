import { NestFactory } from '@nestjs/core';
import { CoreapiModule } from './coreapi.module';
import { DocumentBuilder, SwaggerModule } from '@nestjs/swagger';
import { ValidationPipe } from '@nestjs/common';
import { HttpErrorFilter } from '@app/global/middleware/exception';
import * as compression from 'compression';
import * as cookieParser from 'cookie-parser';
import * as dotenv from 'dotenv';
import { startKafkaConsumer } from '@app/global/utility/kafka/kafka-topics';
import { CASE_ACCESS_CHANGED_TOPIC } from '@app/global/case-access';
dotenv.config({ path: `.env.${process.env.NODE_ENV ? process.env.NODE_ENV : 'development'}` });
import { ConfigService } from '@nestjs/config';
import * as bodyParser from 'body-parser';
import { installHttpSurfaceGuards } from './http-surface';
import { applyTeamUsersDocs } from '@app/platform-cloud/docs/team-users.docs';
import { applyCodeTableDocs } from '@app/platform-cloud/docs/code-tables.docs';
import { applyCommentsDocs } from '@app/platform-cloud/docs/comments.docs';



async function bootstrap() {
  const app = await NestFactory.create(CoreapiModule);

  // First handler on the Express stack, ahead of Nest's middleware and routes (registered later, in
  // app.init()): refuse HEAD, which skipped the method-scoped JwtMiddleware while the GET handler
  // still ran.
  installHttpSurfaceGuards(app);

  // Task 30 fix round 1 (I2): coreapi now consumes CASE-ACCESS-CHANGED (its gate cache); a missing topic must not stop
  // start-up (Task 24 fix round 1, I1), so it is ensured first, as realtime-server and socket-app do.
  await startKafkaConsumer(app, 'coreapi-group', [CASE_ACCESS_CHANGED_TOPIC]);

  app.use(cookieParser());

  // Enable CORS
  app.enableCors({
    origin: true,
    methods: 'GET,HEAD,PUT,PATCH,POST,DELETE,OPTIONS',
    allowedHeaders: 'Content-Type, Accept, Authorization, X-QFact-Worksheet',
    credentials: true,
  });

  // Increase the JSON payload limit
  app.use(bodyParser.json({ limit: '50mb' }));
  app.use(bodyParser.urlencoded({ limit: '50mb', extended: true }));
  // Enable compression middleware
  app.use(compression());

  const config = new DocumentBuilder()
    .setTitle('Etabella Core API')
    .setDescription('API description')
    .setVersion('1.0')
    // .addTag('Alpha')
    .addServer(process.env.NODE_ENV === 'production' ? '/coreapi' : '')
    .addBearerAuth(
      { type: 'http', scheme: 'bearer', bearerFormat: 'JWT' },
      'JWT', // This is the name used to reference the Security Scheme in the Swagger UI.
    )
    .build();

  // Add the `/authapi` prefix in Swagger only for production environment
  if (process.env.NODE_ENV === 'production') {
    console.log('PRODUCTION MODE')
    // config.addServer('/authapi');
  }
  // Swagger docs of the shared DTOs this host mounts (common/myteamusers, common/getcode, comments/*): the shared
  // classes carry none (D9a).
  applyTeamUsersDocs();
  applyCodeTableDocs('core');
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
  
  await app.listen(configService.get('PORT_COREAPI'));
}
bootstrap();
