-- =====================================================================================================================
-- ROLLBACK of dev_etabella_tech_uuid_2026-12-16_bundle_j_repair_hide_rows.sql: removes exactly the hide rows that
-- script added (their "nBMPid" values are recorded in its header after the apply; fill them in below). This DELETES
-- rows and widens access again: run it only on the owner's explicit approval of this exact operation.
-- =====================================================================================================================
\set ON_ERROR_STOP on
BEGIN;
DO $guard$ BEGIN
  IF current_database() <> 'etabella_tech_uuid' AND current_database() NOT LIKE 'etabella\_scratch\_loopfix%' THEN
    RAISE EXCEPTION 'Refused on "%". Nothing was changed.', current_database();
  END IF;
END $guard$;
DELETE FROM public."BMPermission"
 WHERE "nBMPid" = ANY (:'ids'::uuid[])
   AND "nBundleid" IN ('98bd0fb6-381a-482d-91e9-42c1824476b7', '0bc9531a-91c7-4b60-a11f-77179e811cc2',
                       '17e50e1e-2fd2-48af-bbcd-68f3f8e2cac8', 'cb8ac769-553f-478a-ad49-26c6f616600b');
COMMIT;
-- Run: psql ... -v ids='{4c1485ae-cb75-46e7-b0ec-ee5a80cee9d3,0eb911a7-97ad-46ed-b3a9-33695bdd28de,6c905f54-aaef-40cb-b0d2-a51f79e02c70,0e06d666-c25f-475a-bfc2-15617571acc4,9dc9fb6c-3329-4dea-b009-5f2172ae8cff,385f73e9-7138-4e06-855e-d43542029ac0,cee1b687-2975-4885-9e97-9bc465494e3f,413d218b-0e6e-4927-8f06-716c412ef3da}' -f this file
-- (the 8 rows added on etabella_tech_uuid 2026-12-16 13:04 IST)
