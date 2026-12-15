import { plainToInstance } from 'class-transformer';
import { validate } from 'class-validator';
import { autolinkStartReq } from './autolink.interface';

const BASE = { nCaseid: '11111111-1111-4111-8111-111111111111', nSectionid: '22222222-2222-4222-8222-222222222222' };

async function errors(extra: Record<string, unknown>) {
  const found = await validate(plainToInstance(autolinkStartReq, { ...BASE, ...extra }));
  return found.map(e => e.property);
}

describe('autolinkStartReq.cKinds (v2.1: link by tab references, exhibit numbers, or both)', () => {
  it('is optional (both, as before) and takes T, E or TE', async () => {
    await expect(errors({})).resolves.toEqual([]);
    for (const k of ['T', 'E', 'TE']) await expect(errors({ cKinds: k })).resolves.toEqual([]);
  });

  it('refuses any other value', async () => {
    for (const k of ['X', 'ET', 't', '', 1]) await expect(errors({ cKinds: k })).resolves.toEqual(['cKinds']);
  });
});
