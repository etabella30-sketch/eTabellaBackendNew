import {
  ACCESS_LIMIT_DATE_RE, CASE_ZONE_SQL, effectiveZone, isIanaZone, parseYmd, serverDefaultZone, startOfNextDayUtc,
} from './access-limit-zone';

/*
 * Task 27 R4: a limit chosen as a calendar day is valid through the END of that day in the CASE time zone. The server
 * stores the exclusive boundary: the start of the next day in that zone, as a UTC instant.
 */
describe('access limit zone (Task 27 R4)', () => {
  const iso = (ymd: string, zone: string) => startOfNextDayUtc(ymd, zone)?.toISOString();

  it.each([
    ['Europe/London', '2027-01-14', '2027-01-15T00:00:00.000Z'],
    ['Europe/London', '2027-07-14', '2027-07-14T23:00:00.000Z'],
    ['Asia/Kolkata', '2027-01-14', '2027-01-14T18:30:00.000Z'],
    ['America/New_York', '2027-01-14', '2027-01-15T05:00:00.000Z'],
    ['America/New_York', '2027-07-14', '2027-07-15T04:00:00.000Z'],
    ['UTC', '2027-12-31', '2028-01-01T00:00:00.000Z'],
    ['Asia/Kolkata', '2028-02-28', '2028-02-28T18:30:00.000Z'],
  ])('%s, last valid day %s -> boundary %s', (zone, ymd, want) => {
    expect(iso(ymd, zone)).toBe(want);
  });

  it.each([
    // America/New_York springs forward on 2027-03-14 at 02:00 and falls back on 2027-11-07 at 02:00.
    ['America/New_York', '2027-03-13', '2027-03-14T05:00:00.000Z'],
    ['America/New_York', '2027-03-14', '2027-03-15T04:00:00.000Z'],
    ['America/New_York', '2027-11-06', '2027-11-07T04:00:00.000Z'],
    ['America/New_York', '2027-11-07', '2027-11-08T05:00:00.000Z'],
    // Europe/London: 2027-03-28 01:00 GMT -> BST, 2027-10-31 02:00 BST -> GMT.
    ['Europe/London', '2027-03-27', '2027-03-28T00:00:00.000Z'],
    ['Europe/London', '2027-03-28', '2027-03-28T23:00:00.000Z'],
    ['Europe/London', '2027-10-30', '2027-10-30T23:00:00.000Z'],
    ['Europe/London', '2027-10-31', '2027-11-01T00:00:00.000Z'],
  ])('a DST change day: %s %s -> %s', (zone, ymd, want) => {
    expect(iso(ymd, zone)).toBe(want);
  });

  it.each([
    // Midnight does not exist (00:00 -> 01:00): the first valid instant of the next day.
    ['America/Santiago', '2026-09-05', '2026-09-06T04:00:00.000Z'],
    ['America/Havana', '2027-03-13', '2027-03-14T05:00:00.000Z'],
    ['Asia/Beirut', '2027-03-27', '2027-03-27T22:00:00.000Z'],
  ])('a DST gap at midnight: %s %s -> the first valid instant %s', (zone, ymd, want) => {
    expect(iso(ymd, zone)).toBe(want);
  });

  it('midnight happening twice (fall back 01:00 -> 00:00): the earlier one', () => {
    // America/Havana 2027-11-07 01:00 -04 -> 00:00 -05: local midnight at 04:00Z and again at 05:00Z.
    expect(iso('2027-11-06', 'America/Havana')).toBe('2027-11-07T04:00:00.000Z');
    // America/Santiago 2027-04-03 24:00 -03 -> 23:00 -04: the day after starts only at 00:00 -04.
    expect(iso('2027-04-03', 'America/Santiago')).toBe('2027-04-04T04:00:00.000Z');
  });

  it('every boundary is the first instant whose local day is after the chosen day', () => {
    const fmt = (z: string) => new Intl.DateTimeFormat('en-CA', { timeZone: z, year: 'numeric', month: '2-digit', day: '2-digit' });
    for (const zone of ['Europe/London', 'America/New_York', 'Asia/Kolkata', 'America/Santiago', 'Australia/Lord_Howe', 'Pacific/Chatham']) {
      for (let day = Date.UTC(2026, 0, 1); day < Date.UTC(2028, 0, 1); day += 86_400_000 * 3) {
        const ymd = new Date(day).toISOString().slice(0, 10);
        const t = startOfNextDayUtc(ymd, zone)!.getTime();
        expect(fmt(zone).format(t - 1)).toBe(ymd);
        expect(fmt(zone).format(t) > ymd).toBe(true);
      }
    }
  });

  it('rejects impossible days and malformed input', () => {
    for (const bad of ['2027-02-29', '2027-13-01', '2027-00-10', '2027-01-32', '2027-1-14', ' 2027-01-14', '2027-01-14T00:00:00Z', '', null, 5]) {
      expect(parseYmd(bad as any)).toBeNull();
      expect(startOfNextDayUtc(bad as any, 'UTC')).toBeNull();
    }
    expect(parseYmd('2028-02-29')).toEqual({ y: 2028, m: 2, d: 29 });
    expect(ACCESS_LIMIT_DATE_RE.test('2027-01-14')).toBe(true);
    expect(startOfNextDayUtc('2027-01-14', 'Not/AZone')).toBeNull();
  });

  it('isIanaZone accepts real IANA names only', () => {
    expect(isIanaZone('Europe/London')).toBe(true);
    expect(isIanaZone('UTC')).toBe(true);
    for (const bad of ['Not/AZone', '', ' ', null, undefined, 42, 'x'.repeat(80), 'Europe/London; DROP']) {
      expect(isIanaZone(bad as any)).toBe(false);
    }
  });

  it('effective zone: the case zone, else the server default for sessions, else UTC', () => {
    expect(effectiveZone('Asia/Kolkata', 'Europe/London')).toBe('Asia/Kolkata');
    expect(effectiveZone(null, 'Europe/London')).toBe('Europe/London');
    expect(effectiveZone('', 'Europe/London')).toBe('Europe/London');
    expect(effectiveZone('Bogus/Zone', 'Europe/London')).toBe('Europe/London');
    expect(effectiveZone(null, 'Bogus/Zone')).toBe('UTC');
    expect(effectiveZone(null, null)).toBe('UTC');
    expect(effectiveZone(undefined)).toBe(serverDefaultZone());
  });

  it('serverDefaultZone is the zone the realtime sessions default to (Intl resolved zone), else UTC', () => {
    const want = Intl.DateTimeFormat().resolvedOptions().timeZone;
    expect(serverDefaultZone()).toBe(isIanaZone(want) ? want : 'UTC');
  });

  it('CASE_ZONE_SQL reads cHearingTimezone without failing when the column is absent', () => {
    expect(CASE_ZONE_SQL).toContain(`to_jsonb(c)->>'cHearingTimezone'`);
    expect(CASE_ZONE_SQL).toContain('ANY($1::uuid[])');
  });
});

describe('ACCESS_LIMIT_DEFAULT_TZ (Task 27 fix 1, M9)', () => {
  const saved = process.env.ACCESS_LIMIT_DEFAULT_TZ;
  afterEach(() => {
    if (saved === undefined) delete process.env.ACCESS_LIMIT_DEFAULT_TZ; else process.env.ACCESS_LIMIT_DEFAULT_TZ = saved;
  });
  const processZone = () => {
    const z = Intl.DateTimeFormat().resolvedOptions().timeZone;
    return isIanaZone(z) ? z : 'UTC';
  };

  it('a valid IANA name in ACCESS_LIMIT_DEFAULT_TZ is the default zone (and so the no-case-zone fallback)', () => {
    process.env.ACCESS_LIMIT_DEFAULT_TZ = 'America/New_York';
    expect(serverDefaultZone()).toBe('America/New_York');
    expect(effectiveZone(null)).toBe('America/New_York');
    expect(effectiveZone('Asia/Kolkata')).toBe('Asia/Kolkata');
  });

  it('unset, empty or not an IANA name: the process zone', () => {
    for (const v of [undefined, '', 'Mars/Olympus', 'Europe/London; DROP']) {
      if (v === undefined) delete process.env.ACCESS_LIMIT_DEFAULT_TZ; else process.env.ACCESS_LIMIT_DEFAULT_TZ = v;
      expect(serverDefaultZone()).toBe(processZone());
    }
  });
});
