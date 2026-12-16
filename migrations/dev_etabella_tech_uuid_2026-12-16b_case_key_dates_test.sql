-- Test of dev_etabella_tech_uuid_2026-12-16b_case_key_dates.sql. ISOLATED test database (etabella) only.
-- One transaction, ROLLED BACK at the end: every fixture row exists only inside it. Each check prints "PASS <name>";
-- the first mismatch raises an exception and stops the run (psql exits non-zero).
-- Without the migration applied the first call fails: function public.et_case_keydate_save(json, refcursor) does not
-- exist (the RED step).
--   docker cp <this file> iso-postgres:/tmp/t.sql
--   docker exec iso-postgres sh -c 'psql -U postgres -d etabella -v ON_ERROR_STOP=1 -f /tmp/t.sql'
\set ON_ERROR_STOP on
BEGIN;

DO $guard$
BEGIN
  IF current_database() <> 'etabella' THEN
    RAISE EXCEPTION 'This test is for the isolated test database (etabella); it refuses to run on "%".', current_database();
  END IF;
END
$guard$;

SET LOCAL client_min_messages = notice;
SET LOCAL TimeZone = 'Asia/Kolkata';

-- One call of a function: all rows of its cursor as a jsonb array.
CREATE FUNCTION pg_temp.call(fn text, p jsonb) RETURNS jsonb LANGUAGE plpgsql AS $f$
DECLARE c refcursor := 'kd_test'; r jsonb := '[]'::jsonb; x record;
BEGIN
  EXECUTE format('SELECT public.%I($1::json, $2)', fn) USING p::text, c;
  LOOP
    FETCH c INTO x; EXIT WHEN NOT FOUND;
    r := r || to_jsonb(x);
  END LOOP;
  CLOSE c;
  RETURN r;
END $f$;
CREATE FUNCTION pg_temp.ok(name text, cond boolean) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  IF cond IS DISTINCT FROM true THEN RAISE EXCEPTION 'FAIL %', name; END IF;
  RAISE NOTICE 'PASS %', name;
END $f$;
CREATE FUNCTION pg_temp.eq(name text, got jsonb, want jsonb) RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL %: got %, want %', name, got, want; END IF;
  RAISE NOTICE 'PASS %', name;
END $f$;

DO $t$
DECLARE
  cs  uuid := gen_random_uuid(); oc uuid := gen_random_uuid();
  u1  uuid := gen_random_uuid(); u2 uuid := gen_random_uuid();
  r jsonb; idA uuid; idB uuid; idO uuid; n int; rec record;
BEGIN
  -- Empty case: no rows.
  PERFORM pg_temp.eq('list of a case with no dates is empty', pg_temp.call('et_case_keydate_list', jsonb_build_object('nCaseid', cs)), '[]');

  -- Add two dates (later one first) and one in another case.
  r := pg_temp.call('et_case_keydate_save', jsonb_build_object('nCaseid', cs, 'nKeydateid', NULL, 'dDate', '2027-03-10',
        'cTitle', '  Witness statements due  ', 'bDone', false, 'nMasterid', u1));
  PERFORM pg_temp.ok('save (add) returns exactly one row', jsonb_array_length(r) = 1);
  idA := (r -> 0 ->> 'nKeydateid')::uuid;
  PERFORM pg_temp.eq('save (add) returns the saved row, title trimmed',
    (r -> 0) - 'nKeydateid', '{"nCaseid": null, "dDate": "2027-03-10", "cTitle": "Witness statements due", "bDone": false}'::jsonb
      || jsonb_build_object('nCaseid', cs));
  r := pg_temp.call('et_case_keydate_save', jsonb_build_object('nCaseid', cs, 'dDate', '2027-02-01', 'cTitle', 'Pre-hearing review',
        'nMasterid', u1));
  idB := (r -> 0 ->> 'nKeydateid')::uuid;
  PERFORM pg_temp.eq('save without nKeydateid or bDone adds, not done', r -> 0 -> 'bDone', 'false');
  r := pg_temp.call('et_case_keydate_save', jsonb_build_object('nCaseid', oc, 'dDate', '2027-01-01', 'cTitle', 'Other case date', 'nMasterid', u2));
  idO := (r -> 0 ->> 'nKeydateid')::uuid;
  SELECT "nCreateId" = u1 AND "dCreateDt" IS NOT NULL AND "nUpdateId" IS NULL AND "dUpdateDt" IS NULL AS ok INTO rec
    FROM "CaseKeyDate" WHERE "nKeydateid" = idA;
  PERFORM pg_temp.ok('add stamps nCreateId and dCreateDt only', rec.ok);

  -- List: date order, only this case, only the four columns.
  PERFORM pg_temp.eq('list is in date order, this case only, four columns',
    pg_temp.call('et_case_keydate_list', jsonb_build_object('nCaseid', cs)),
    jsonb_build_array(
      jsonb_build_object('nKeydateid', idB, 'dDate', '2027-02-01', 'cTitle', 'Pre-hearing review', 'bDone', false),
      jsonb_build_object('nKeydateid', idA, 'dDate', '2027-03-10', 'cTitle', 'Witness statements due', 'bDone', false)));
  -- Same date: ordered by title.
  PERFORM pg_temp.call('et_case_keydate_save', jsonb_build_object('nCaseid', cs, 'dDate', '2027-02-01', 'cTitle', 'Afternoon bundle check', 'nMasterid', u1));
  PERFORM pg_temp.eq('same date: ordered by title',
    (SELECT jsonb_agg(e ->> 'cTitle') FROM jsonb_array_elements(pg_temp.call('et_case_keydate_list', jsonb_build_object('nCaseid', cs))) e),
    '["Afternoon bundle check", "Pre-hearing review", "Witness statements due"]');

  -- Edit one (move it ahead of the other).
  r := pg_temp.call('et_case_keydate_save', jsonb_build_object('nCaseid', cs, 'nKeydateid', idA, 'dDate', '2027-01-05',
        'cTitle', 'Witness statements (moved)', 'bDone', false, 'nMasterid', u2));
  PERFORM pg_temp.eq('edit returns the edited row', r -> 0, jsonb_build_object('nKeydateid', idA, 'nCaseid', cs, 'dDate', '2027-01-05',
        'cTitle', 'Witness statements (moved)', 'bDone', false));
  SELECT "nUpdateId" = u2 AND "dUpdateDt" IS NOT NULL AND "nCreateId" = u1 AS ok INTO rec FROM "CaseKeyDate" WHERE "nKeydateid" = idA;
  PERFORM pg_temp.ok('edit stamps nUpdateId and dUpdateDt, keeps the creator', rec.ok);
  PERFORM pg_temp.eq('the edited date now sorts first', pg_temp.call('et_case_keydate_list', jsonb_build_object('nCaseid', cs)) -> 0 -> 'nKeydateid', to_jsonb(idA));

  -- Mark done.
  r := pg_temp.call('et_case_keydate_save', jsonb_build_object('nCaseid', cs, 'nKeydateid', idA, 'dDate', '2027-01-05',
        'cTitle', 'Witness statements (moved)', 'bDone', true, 'nMasterid', u1));
  PERFORM pg_temp.eq('mark done', r -> 0 -> 'bDone', 'true');
  PERFORM pg_temp.eq('done shows in the list', pg_temp.call('et_case_keydate_list', jsonb_build_object('nCaseid', cs)) -> 0 -> 'bDone', 'true');

  -- Another case's id with this case's id: no row, nothing changes. Also the other direction.
  r := pg_temp.call('et_case_keydate_save', jsonb_build_object('nCaseid', oc, 'nKeydateid', idA, 'dDate', '2030-01-01',
        'cTitle', 'HIJACKED', 'bDone', false, 'nMasterid', u2));
  PERFORM pg_temp.eq('save with another case''s nCaseid returns no row', r, '[]');
  SELECT "cTitle" = 'Witness statements (moved)' AND "dDate" = '2027-01-05' AND "bDone" AND "nCaseid" = cs AS ok INTO rec
    FROM "CaseKeyDate" WHERE "nKeydateid" = idA;
  PERFORM pg_temp.ok('that save changed nothing', rec.ok);
  PERFORM pg_temp.eq('save of an unknown id returns no row',
    pg_temp.call('et_case_keydate_save', jsonb_build_object('nCaseid', cs, 'nKeydateid', gen_random_uuid(), 'dDate', '2030-01-01', 'cTitle', 'x', 'nMasterid', u1)), '[]');
  PERFORM pg_temp.eq('remove with another case''s nCaseid returns no row',
    pg_temp.call('et_case_keydate_remove', jsonb_build_object('nCaseid', oc, 'nKeydateid', idA, 'nMasterid', u2)), '[]');
  PERFORM pg_temp.ok('that remove changed nothing', NOT (SELECT "bRemoved" FROM "CaseKeyDate" WHERE "nKeydateid" = idA));
  PERFORM pg_temp.eq('the other case''s list is untouched', (SELECT jsonb_agg(e ->> 'cTitle') FROM jsonb_array_elements(
    pg_temp.call('et_case_keydate_list', jsonb_build_object('nCaseid', oc))) e), '["Other case date"]');

  -- Remove (soft): returns the id, row stays with bRemoved, list drops it.
  SELECT count(*) INTO n FROM "CaseKeyDate" WHERE "nCaseid" = cs;
  r := pg_temp.call('et_case_keydate_remove', jsonb_build_object('nCaseid', cs, 'nKeydateid', idB, 'nMasterid', u2));
  PERFORM pg_temp.eq('remove returns the id', r, jsonb_build_array(jsonb_build_object('nKeydateid', idB)));
  PERFORM pg_temp.eq('no row is deleted by remove', to_jsonb((SELECT count(*) FROM "CaseKeyDate" WHERE "nCaseid" = cs)), to_jsonb(n));
  SELECT "bRemoved" AND "nUpdateId" = u2 AND "dUpdateDt" IS NOT NULL AND "cTitle" = 'Pre-hearing review' AS ok INTO rec
    FROM "CaseKeyDate" WHERE "nKeydateid" = idB;
  PERFORM pg_temp.ok('the removed row still exists with bRemoved, nUpdateId, dUpdateDt', rec.ok);
  PERFORM pg_temp.eq('list no longer shows the removed row',
    (SELECT jsonb_agg(e ->> 'cTitle') FROM jsonb_array_elements(pg_temp.call('et_case_keydate_list', jsonb_build_object('nCaseid', cs))) e),
    '["Witness statements (moved)", "Afternoon bundle check"]');
  PERFORM pg_temp.eq('removing it again returns no row',
    pg_temp.call('et_case_keydate_remove', jsonb_build_object('nCaseid', cs, 'nKeydateid', idB, 'nMasterid', u1)), '[]');
  PERFORM pg_temp.eq('a removed row cannot be edited (no row)',
    pg_temp.call('et_case_keydate_save', jsonb_build_object('nCaseid', cs, 'nKeydateid', idB, 'dDate', '2027-02-01', 'cTitle', 'Back again', 'nMasterid', u1)), '[]');
  PERFORM pg_temp.ok('the removed row was not changed by that save',
    (SELECT "cTitle" FROM "CaseKeyDate" WHERE "nKeydateid" = idB) = 'Pre-hearing review');

  -- Title rules: blank, spaces only, 201 characters are refused; 200 is accepted.
  BEGIN
    PERFORM pg_temp.call('et_case_keydate_save', jsonb_build_object('nCaseid', cs, 'dDate', '2027-04-01', 'cTitle', '', 'nMasterid', u1));
    RAISE EXCEPTION 'FAIL a blank title was accepted';
  EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS a blank title is refused (check_violation)';
  END;
  BEGIN
    PERFORM pg_temp.call('et_case_keydate_save', jsonb_build_object('nCaseid', cs, 'dDate', '2027-04-01', 'cTitle', '     ', 'nMasterid', u1));
    RAISE EXCEPTION 'FAIL a spaces-only title was accepted';
  EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS a spaces-only title is refused (check_violation)';
  END;
  BEGIN
    PERFORM pg_temp.call('et_case_keydate_save', jsonb_build_object('nCaseid', cs, 'dDate', '2027-04-01', 'cTitle', repeat('x', 201), 'nMasterid', u1));
    RAISE EXCEPTION 'FAIL a 201-character title was accepted';
  EXCEPTION WHEN check_violation OR string_data_right_truncation THEN RAISE NOTICE 'PASS a 201-character title is refused';
  END;
  BEGIN
    UPDATE "CaseKeyDate" SET "cTitle" = '   ' WHERE "nKeydateid" = idA;
    RAISE EXCEPTION 'FAIL the table accepted a blank title directly';
  EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS the table CHECK refuses a blank title directly';
  END;
  r := pg_temp.call('et_case_keydate_save', jsonb_build_object('nCaseid', cs, 'dDate', '2027-04-01', 'cTitle', repeat('y', 200), 'nMasterid', u1));
  PERFORM pg_temp.eq('a 200-character title is accepted', to_jsonb(length(r -> 0 ->> 'cTitle')), '200');
  PERFORM pg_temp.eq('the saved date is a date, not shifted by the session time zone', r -> 0 -> 'dDate', '"2027-04-01"');

  -- The functions never delete: the table's row count only went up.
  PERFORM pg_temp.ok('the three functions exist as refcursor functions',
    (SELECT count(*) FROM pg_proc WHERE proname IN ('et_case_keydate_list','et_case_keydate_save','et_case_keydate_remove')
        AND prorettype = 'refcursor'::regtype) = 3);
  PERFORM pg_temp.ok('no function body contains DELETE',
    (SELECT count(*) FROM pg_proc WHERE proname IN ('et_case_keydate_list','et_case_keydate_save','et_case_keydate_remove')
        AND prosrc ~* '\mdelete\M') = 0);
END
$t$;

ROLLBACK;
