-- ROLLBACK of repair R-B (dev_etabella_tech_uuid_2026-12-16_xsec_rb_alpha_private_folders.sql): hangs the 14 private
-- "Raj" / "new utility" folders back under the shared "Raj" 05f6cf5d / "new utility" 6b54cabf, exactly as found on
-- 2026-12-16. The folder-move trigger (fixed 2026-12-16) puts their depth back (0 -> 1, sub-folders 1 -> 2); counts
-- move 0. Only when all 14 are as R-B left them; otherwise nothing is changed.
\set ON_ERROR_STOP on
BEGIN;
CREATE TEMP TABLE r_b (cid uuid PRIMARY KEY, csec uuid NOT NULL, old_parent uuid NOT NULL) ON COMMIT DROP;
INSERT INTO r_b VALUES
 ('bb1ca88c-c066-405e-a3f7-fdeba63b9d28','122a21c9-a717-4bbd-908a-22519ab614cd','6b54cabf-07a7-486d-b064-6d1fdc4c1830'),
 ('fa8efb70-8916-492a-8263-d44e776610f7','94d9d28f-0ed2-4727-9af1-d2a204b0046c','6b54cabf-07a7-486d-b064-6d1fdc4c1830'),
 ('5af8160d-46d8-43f3-9e97-f6eb1642d3f4','ea8048bb-5579-48d9-98dd-3d0f353a9588','6b54cabf-07a7-486d-b064-6d1fdc4c1830'),
 ('761c7784-3ca7-436c-818e-f3d60358a61d','765f9427-ae82-4f6b-8a1c-d163c6c0ac8e','6b54cabf-07a7-486d-b064-6d1fdc4c1830'),
 ('29a27cc7-fb6f-4e04-ac77-538139a76477','84b696cf-3dbd-48f0-be34-b6badab55c1a','6b54cabf-07a7-486d-b064-6d1fdc4c1830'),
 ('17a1b22e-4fba-4c01-9f5c-6dae6b0f7dfb','785b125c-41d6-4b8f-815a-25c7f59141b5','6b54cabf-07a7-486d-b064-6d1fdc4c1830'),
 ('5873db84-15b5-4b6b-8bfd-d4aa076e7246','2fdfad99-586a-41f3-b69a-7484f6e5c411','6b54cabf-07a7-486d-b064-6d1fdc4c1830'),
 ('15f24cef-6942-4dbc-bf03-9d2ed44350a1','122a21c9-a717-4bbd-908a-22519ab614cd','05f6cf5d-59fa-4431-8e60-67ad8c4b4018'),
 ('e946d4a7-c36f-4468-9ea8-50c824beb2ea','94d9d28f-0ed2-4727-9af1-d2a204b0046c','05f6cf5d-59fa-4431-8e60-67ad8c4b4018'),
 ('c9e01a74-1d08-4097-b1de-7f2523dfb64e','ea8048bb-5579-48d9-98dd-3d0f353a9588','05f6cf5d-59fa-4431-8e60-67ad8c4b4018'),
 ('cd0b1ece-db59-4424-9921-31c03f566aa0','765f9427-ae82-4f6b-8a1c-d163c6c0ac8e','05f6cf5d-59fa-4431-8e60-67ad8c4b4018'),
 ('9184a89c-fcb7-4aad-8a1e-cefd09d80d29','84b696cf-3dbd-48f0-be34-b6badab55c1a','05f6cf5d-59fa-4431-8e60-67ad8c4b4018'),
 ('ee5a55da-b94d-43d7-b4b5-95719d985e22','785b125c-41d6-4b8f-815a-25c7f59141b5','05f6cf5d-59fa-4431-8e60-67ad8c4b4018'),
 ('825339b5-af1f-45be-9538-da1ed9b55bc7','2fdfad99-586a-41f3-b69a-7484f6e5c411','05f6cf5d-59fa-4431-8e60-67ad8c4b4018');
DO $g$ BEGIN
  IF current_database() <> 'etabella_tech_uuid' THEN RAISE EXCEPTION 'ABORT wrong database'; END IF;
  IF (SELECT count(*) FROM "BundleMaster" b JOIN r_b r ON r.cid = b."nBundleid"
       WHERE b."nSectionid" = r.csec AND b."nParentBundleid" IS NULL) <> 14 THEN RAISE EXCEPTION 'ABORT rows are not as R-B left them'; END IF;
  IF (SELECT count(DISTINCT b."nBundleid") FROM "BundleMaster" b JOIN r_b r ON r.old_parent = b."nBundleid") <> 2
    THEN RAISE EXCEPTION 'ABORT a shared parent folder no longer exists'; END IF;
END $g$;
UPDATE "BundleMaster" b SET "nParentBundleid" = r.old_parent FROM r_b r
 WHERE b."nBundleid" = r.cid AND b."nSectionid" = r.csec AND b."nParentBundleid" IS NULL;  -- expect UPDATE 14
COMMIT;
