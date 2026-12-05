import { JwtMiddleware } from '@app/global/middleware/jwt.middleware';
import { BatchController } from '../../controllers/batch/batch.controller';
import { BatchModule } from './batch.module';

/**
 * Every /batch/* route (download, uploadedfilecols, uploadbatchfile, ...) must sit behind
 * JwtMiddleware, which also overwrites nMasterid with the signed-in user's id.
 */
describe('BatchModule sign-in wiring', () => {
  it('applies JwtMiddleware to the whole BatchController', () => {
    const forRoutes = jest.fn();
    const apply = jest.fn(() => ({ forRoutes, exclude: jest.fn(() => ({ forRoutes })) }));
    new BatchModule().configure({ apply } as any);

    expect(apply).toHaveBeenCalledWith(JwtMiddleware);
    expect(forRoutes).toHaveBeenCalledWith(BatchController);
  });

  it('JwtMiddleware refuses a /batch/download request that carries no token, before the route runs', async () => {
    const mw = new JwtMiddleware({} as any, { get: jest.fn() } as any, {} as any);
    const res: any = { status: jest.fn(() => res), json: jest.fn(() => res) };
    const next = jest.fn();
    jest.spyOn(console, 'log').mockImplementation(() => undefined);
    await mw.use({ method: 'GET', originalUrl: '/batch/download?cPath=x', headers: {}, cookies: {}, query: {} } as any, res, next);
    expect(next).not.toHaveBeenCalled();
    expect(res.status).toHaveBeenCalledWith(403);
  });
});
