import { MiddlewareConsumer, Module, NestModule } from '@nestjs/common';
import { SharedModule } from '../../shared/shared.module';
import { ContactController } from '../../controllers/contact/contact.controller';
import { ContactService } from '../../services/contact/contact.service';
import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { PresentationCardMiddleware } from '../presentation-card/presentation-card.middleware';
// import { ContactFgaService } from '../../services/contact-fga/contact-fga.service';

@Module({
  imports: [SharedModule],
  controllers: [ContactController],
  providers: [ContactService
    // , ContactFgaService
  ],
})
export class ContactModule implements NestModule {
  configure(consumer: MiddlewareConsumer) {
    consumer.apply(JwtMiddleware).forRoutes(ContactController);
    // Presentation card (plan 2026-12-13-presentation-card): the key of each participant read and write and of a role or
    // organisation create, after the sign-in (token user in nMasterid, req.isAdmin).
    consumer.apply(PresentationCardMiddleware).forRoutes(ContactController);
  }
}
