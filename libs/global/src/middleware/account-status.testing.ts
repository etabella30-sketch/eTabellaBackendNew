/**
 * Test support for HTTP pipeline specs that run the real JwtMiddleware over a stubbed Redis (not production code;
 * imported only by *.spec.ts files).
 *
 * Since G2 the sign-in check reads the caller's account (`ustatus/<nUserid>` in Redis, else UserMaster). A spec whose
 * Redis stub answers only the session key wraps its getValue implementation with this: `ustatus/<id>` is then
 * answered as a cached, active account whose admin flag mirrors that user's session (`user/<id>` -> `a`), so the
 * middleware behaves as before G2 for an active account and the spec's database stub is not asked for it.
 */
export function withActiveAccountCache<F extends (key: string, ...rest: any[]) => any>(getValue: F): F {
  return (async (key: string, ...rest: any[]) => {
    if (typeof key === 'string' && key.startsWith('ustatus/')) {
      let admin = false;
      try {
        admin = JSON.parse(await getValue(`user/${key.slice('ustatus/'.length)}`, ...rest))?.a === true;
      } catch {
        admin = false;
      }
      return JSON.stringify({ s: 'A', a: admin });
    }
    return getValue(key, ...rest);
  }) as unknown as F;
}
