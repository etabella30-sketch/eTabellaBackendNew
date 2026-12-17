-- Test of dev_etabella_tech_uuid_2026-12-15_pagination_section_label_keys.sql. ISOLATED test database only.
-- Everything runs in one transaction that is ROLLED BACK: the task, its details and the log row it makes are undone.
-- Uses the first section of the test case DOCKER-TEST (6c3da821-...) that has paginatable PDFs.
\set ON_ERROR_STOP on
BEGIN;

DO $test$
DECLARE
  test_case constant uuid := '6c3da821-9d87-4d9b-95c3-1c6e870d07fb';
  section uuid; admin uuid; cur refcursor := 'pag_label_keys_test'; r record; j jsonb; style jsonb;
BEGIN
  SELECT bd."nSectionid" INTO section
    FROM "BundleDetail" bd JOIN "SectionMaster" s ON s."nSectionid" = bd."nSectionid"
   WHERE s."nCaseid" = test_case AND bd."cStatus" = 'C' AND upper(bd."cFiletype") = 'PDF'
     AND coalesce(trim(bd."cTab"), '') <> '' AND bd."cPage" ~ '^1-[0-9]{1,6}$'
   LIMIT 1;
  SELECT "nUserid" INTO admin FROM "UserMaster" WHERE "isAdmin" LIMIT 1;
  IF section IS NULL OR admin IS NULL THEN RAISE EXCEPTION 'no test section or admin in this database'; END IF;

  PERFORM public.et_pagination_section_filedata(json_build_object(
    'nMasterid', admin, 'nCaseid', test_case, 'nSectionid', section, 'bOwnpages', true, 'bIncludenumbered', true,
    'jPagination', json_build_object('fs', '18', 'ft', 'tibo', 'fc', '#112233', 'bc', '#ffffff00', 'cb', '#ffffff00',
      'position', 'BL', 'isHide', false, 'label', 'both', 'layout', 'stack', 'exPosition', 'TL', 'exFs', '12',
      'exPage', true, 'wrap', false, 'shrink', true, 'minFs', '8', 'evil', 'x')), cur);
  FETCH cur INTO r;
  j := to_jsonb(r);
  IF (j ->> 'msg') <> '1' THEN RAISE EXCEPTION 'expected msg 1, got %', j; END IF;
  style := j -> 'jsonData' -> 0 -> 'jPagination';
  -- IS DISTINCT FROM, not <>: a missing key is NULL, and NULL <> 'x' would never raise
  IF style IS NULL THEN RAISE EXCEPTION 'no settings on the first file: %', j; END IF;
  IF style ->> 'label' IS DISTINCT FROM 'both' OR style ->> 'layout' IS DISTINCT FROM 'stack'
     OR style ->> 'exPosition' IS DISTINCT FROM 'TL' OR style ->> 'exFs' IS DISTINCT FROM '12'
     OR style -> 'exPage' IS DISTINCT FROM 'true'::jsonb OR style -> 'wrap' IS DISTINCT FROM 'false'::jsonb
     OR style -> 'shrink' IS DISTINCT FROM 'true'::jsonb OR style ->> 'minFs' IS DISTINCT FROM '8' THEN
    RAISE EXCEPTION 'label keys not kept: %', style;
  END IF;
  IF style ->> 'fs' IS DISTINCT FROM '18' OR style ->> 'position' IS DISTINCT FROM 'BL'
     OR style ->> 'ft' IS DISTINCT FROM 'tibo' THEN
    RAISE EXCEPTION 'older keys changed: %', style;
  END IF;
  IF style ? 'evil' THEN RAISE EXCEPTION 'an unknown key was kept: %', style; END IF;
  IF (SELECT "jsonData" FROM "Paginationtask" WHERE "nPtaskid" = (j ->> 'nPtaskid')::uuid) IS DISTINCT FROM style THEN
    RAISE EXCEPTION 'the task does not carry the same settings';
  END IF;
  CLOSE cur;

  -- older settings (no label keys): the default style, as before
  cur := 'pag_label_keys_test2';
  PERFORM public.et_pagination_section_filedata(json_build_object(
    'nMasterid', admin, 'nCaseid', test_case, 'nSectionid', section, 'bOwnpages', false, 'nStart', 7, 'bIncludenumbered', true,
    'jPagination', json_build_object('fs', '16', 'position', 'TR')), cur);
  FETCH cur INTO r;
  j := to_jsonb(r);
  style := j -> 'jsonData' -> 0 -> 'jPagination';
  IF style IS NULL OR style ? 'label' OR style ->> 'position' IS DISTINCT FROM 'TR'
     OR style ->> 'fc' IS DISTINCT FROM '#000' THEN
    RAISE EXCEPTION 'older settings changed: %', style;
  END IF;
  RAISE NOTICE 'PASS: et_pagination_section_filedata keeps the label keys, drops unknown keys, older settings unchanged';
END;
$test$;

ROLLBACK;
