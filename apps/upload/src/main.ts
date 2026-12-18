import { NestFactory } from '@nestjs/core';
import { UploadModule } from './upload.module';
import { ValidationPipe } from '@nestjs/common';
import { createKafkaOptions } from '@app/global/utility/kafka/kafka.config';
import { DocumentBuilder, SwaggerModule } from '@nestjs/swagger';
import * as compression from 'compression';
import * as cookieParser from 'cookie-parser';
import { ConfigService } from '@nestjs/config';
import { installHttpSurfaceGuards } from '@app/global/utility/http-surface/http-surface';
import * as dotenv from 'dotenv';
import { LOAD_FILE_PATH, loadFileBodyParser } from './utility/load-file-body';
dotenv.config({ path: `.env.${process.env.NODE_ENV ? process.env.NODE_ENV : 'development'}` });


async function bootstrap() {
  const app = await NestFactory.create(UploadModule);

  // First handler on the Express stack, ahead of Nest's middleware and routes (registered later, in
  // app.init()): refuse HEAD, which skips route-scoped middleware (JwtMiddleware) while the GET
  // handler still runs.
  installHttpSurfaceGuards(app);

  app.connectMicroservice(createKafkaOptions('upload-group'));

  await app.startAllMicroservices();

  app.use(cookieParser());

  // POST upload/load-file carries up to 5,000 load file rows: a larger JSON body on that path only, mounted before
  // the app's own parsers (installed in app.init()); every other route keeps the default 100 kB.
  app.use(LOAD_FILE_PATH, loadFileBodyParser());

  // Enable CORS
  app.enableCors({
    origin: true,
    methods: 'GET,HEAD,PUT,PATCH,POST,DELETE,OPTIONS',
    allowedHeaders: 'Content-Type, Accept, Authorization',
    credentials: true,
  });

  // Enable compression middleware
  app.use(compression());
  
  const config = new DocumentBuilder()
    .setTitle('Etabella Core API')
    .setDescription('API description')
    .setVersion('1.0')
    .addServer(process.env.NODE_ENV === 'production' ? '/uploadapi' : '')
    // .addTag('Alpha')
    .addBearerAuth(
      { type: 'http', scheme: 'bearer', bearerFormat: 'JWT' },
      'JWT', // This is the name used to reference the Security Scheme in the Swagger UI.
    )
    .build();


  const document = SwaggerModule.createDocument(app, config);
  SwaggerModule.setup('swagger', app, document);

  app.useGlobalPipes(new ValidationPipe({
    whitelist: true, // Strip out properties that do not have any decorators
    forbidNonWhitelisted: true, // Throw an error when non-whitelisted values are provided
    transform: true, // Automatically transform payloads to be objects typed according to their DTO classes
  }));
  await app.listen(process.env.PORT_UPLOADAPI);
}
bootstrap();
