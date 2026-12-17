-- 2026-12-10e_role_page_display_rules.up.sql
--
-- Owner request 2026-12-10 ("this is the final list now can you update the db as well as the FE"): the role pages'
-- display rules move from the front end's code into "PermissionCatalogue". Until now the front end (admin-role-catalogue.ts:
-- HIDDEN_HEADINGS, OFFERED_GROUPS, MOVED_GROUPS, CASE_OFFER, CASE_LABELS) decided which permissions the global role pages
-- (/admin/roles) and a case's role pages (case card > Roles & permissions) offer, under which card and group, in which
-- order, and with which label in a case. From this script on the database holds those rules and the front end reads them.
--
-- What it does
-- ------------
-- Six new columns on "PermissionCatalogue" (2026-12-09c), filled for all 186 rows, then NOT NULL where said:
--   "cShowHeading" text NOT NULL   the card the role pages show the permission under
--   "cShowGroup"   text NOT NULL   the group inside that card
--   "nShowOrder"   int  NOT NULL   the order on the role pages (1..186, UNIQUE: index PermissionCatalogue_nShowOrder_key)
--   "bShowGlobal"  boolean NOT NULL  offered on the global role pages
--   "bShowCase"    boolean NOT NULL  offered on a case's role pages
--   "cCaseLabel"   text NULL       the label on a case's role pages when it differs (else NULL: "cLabel")
-- and et_pm_catalogue answers them too (same rows, same order by "nOrder", seven columns then these six).
--
-- The values are the owner's final lists of 2026-12-10, exactly what the pages show today:
--   * Cards: Case, People and teams, Roles and access, Documents, Reader and analysis, Workspace, Realtime, Transcripts,
--     Presentation, Exports and outputs, Activity and notifications, Venue boxes (in that order).
--   * Participants (6) show under Presentation > Participants; the Transcripts Output group (Download transcript PDF,
--     Export transcript to Word, Print transcript as PDF, Print Word Index) shows under Documents > Transcript; Auto
--     hyperlink shows right after Stop pagination.
--   * Global pages: 152 offered. Not offered: the Transcripts card (View transcripts, Open Transcript Index, Duplicate
--     transcript, Publish transcript), Venue boxes, and Realtime except Live feed.
--   * Case pages: 131 offered (the boxes the owner ticked; View case and Edit case details; Acknowledge warnings and
--     Change permission switches; Auto hyperlink and the Transcript group kept; no Transcripts card; View live feed super
--     admin only). One case label: access.remove_role "Remove roles created in this case".
--
-- What it does NOT do
-- -------------------
--   * No existing column value changes: "cKey", "cHeading", "cGroup", "cLabel", "bSensitive", "nOrder", "nPMid" of all 186
--     rows stay byte for byte (hash of those seven columns stays 548bdc59a601967d9e373c0bc09d0871). So the role values
--     (jOn lists in "nOrder"), role versions (cVersion), the coverage counts (by "cHeading") and every saved role answer
--     exactly as before.
--   * No role value is written, changed or removed ("RoleCatalogueGrant", "CaseRoleCatalogueGrant" untouched). A permission
--     not offered keeps what a role has stored for it; the pages send it back unchanged on save.
--   * No other function, table or row changes. Nothing is enforced: these columns only decide what the role pages show.
--
-- Effect on the app
-- -----------------
--   * The front end now on the server reads the seven columns it knows and ignores the six new ones: it shows exactly what
--     it shows today. The new front end (same release) shows what the new columns say; with this script's values that is
--     the same page. coreapi passes the rows through as they come (no coreapi build needed).
--   * A permission added later must give the six values in its INSERT (NOT NULL), so the owner decides where it shows.
--   * A later run of 2026-12-10d_auto_hyperlink_permission.up.sql now stops with its own 'Drift' and changes nothing; that
--     script is applied already and is not to be run again.
--
-- Safety
-- ------
--   * One transaction; lock_timeout 5s.
--   * Runs only in etabella_tech_uuid, or in the database named by the session setting etabella.expected_database.
--   * Needs 2026-12-10d first (186 rows).
--   * Drift guard: the catalogue must be exactly 2026-12-10d's 186 rows (count 186 and
--       md5(string_agg(row::text, '|' ORDER BY "nOrder")) = 548bdc59a601967d9e373c0bc09d0871)
--     or exactly this script's result (186 rows, hash d3c932383d749688a889584361494dd6: a second run changes nothing);
--     et_pm_catalogue must be 2026-12-09c's body (28823957c0e070bfe3c0194aa9b28e94) or this script's (bf0f7806a4154296b7641152e6c6926e). Anything else stops
--     with "Drift" and nothing is changed.
--   * The catalogue is locked (ACCESS EXCLUSIVE, for the ALTER TABLE: a role page that loads during the few milliseconds
--     waits) between the check and the end.
--   * After the change the catalogue must be exactly 186 rows with hash d3c932383d749688a889584361494dd6 and the seven
--     old columns must still hash 548bdc59a601967d9e373c0bc09d0871; otherwise the transaction stops and nothing is kept.
--   * Test: 2026-12-10e_role_page_display_rules.test.sql (new, empty etabella_scratch_roles_* database only).
--   * Rollback: 2026-12-10e_role_page_display_rules.down.sql (drops the six columns and the index, puts et_pm_catalogue
--     back; refuses unless the six columns hold exactly this script's values, so it never drops a later change).
--
-- Read-only check before applying ('ready' on a first run, 'applied' after):
--   SELECT CASE WHEN n = 186 AND h = '548bdc59a601967d9e373c0bc09d0871' THEN 'ready'
--               WHEN n = 186 AND h = 'd3c932383d749688a889584361494dd6' THEN 'applied' ELSE 'drift' END AS state, n, h
--     FROM (SELECT count(*)::int AS n, md5(string_agg(c::text, '|' ORDER BY c."nOrder")) AS h
--             FROM public."PermissionCatalogue" c) s;

BEGIN;
SET LOCAL lock_timeout = '5s';

DO $$
BEGIN
  IF current_database() <> COALESCE(NULLIF(current_setting('etabella.expected_database', true), ''), 'etabella_tech_uuid') THEN
    RAISE EXCEPTION 'Wrong database: % (this script runs only in etabella_tech_uuid, or in the database named by etabella.expected_database); nothing was changed', current_database();
  END IF;
  IF to_regclass('public."PermissionCatalogue"') IS NULL THEN
    RAISE EXCEPTION 'Drift: "PermissionCatalogue" does not exist (apply 2026-12-09c_role_catalogue and 2026-12-10d first); nothing was changed';
  END IF;
END $$;

LOCK TABLE public."PermissionCatalogue" IN ACCESS EXCLUSIVE MODE;

DO $$
DECLARE n int; h text; b text;
BEGIN
  SELECT count(*), md5(string_agg(c::text, '|' ORDER BY c."nOrder")) INTO n, h FROM public."PermissionCatalogue" c;
  IF NOT (n = 186 AND h IN ('548bdc59a601967d9e373c0bc09d0871', 'd3c932383d749688a889584361494dd6')) THEN
    RAISE EXCEPTION 'Drift: "PermissionCatalogue" holds % rows with hash % (expected 2026-12-10d''s 186 rows or this script''s result, see the header); nothing was changed', n, h;
  END IF;
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO b FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_pm_catalogue(json, refcursor)');
  IF b IS NULL OR b NOT IN ('28823957c0e070bfe3c0194aa9b28e94', 'bf0f7806a4154296b7641152e6c6926e') THEN
    RAISE EXCEPTION 'Drift: et_pm_catalogue has body hash % (expected 2026-12-09c''s or this script''s, see the header); nothing was changed', b;
  END IF;
END $$;

ALTER TABLE public."PermissionCatalogue"
  ADD COLUMN IF NOT EXISTS "cShowHeading" text,
  ADD COLUMN IF NOT EXISTS "cShowGroup" text,
  ADD COLUMN IF NOT EXISTS "nShowOrder" int,
  ADD COLUMN IF NOT EXISTS "bShowGlobal" boolean,
  ADD COLUMN IF NOT EXISTS "bShowCase" boolean,
  ADD COLUMN IF NOT EXISTS "cCaseLabel" text;

-- The owner's lists (see the header), one row per permission in page order. A row already holding these values (a second
-- run) is not written again.
UPDATE public."PermissionCatalogue" c
   SET "cShowHeading" = v.heading, "cShowGroup" = v.grp, "nShowOrder" = v.ord, "bShowGlobal" = v.g, "bShowCase" = v.k,
       "cCaseLabel" = v.label
  FROM (VALUES
  ('case.view_case', 'Case', 'Case record', 1, true, true, NULL),
  ('case.create_case', 'Case', 'Case record', 2, true, false, NULL),
  ('case.edit_case_details', 'Case', 'Case record', 3, true, true, NULL),
  ('case.archive_and_unarchive_case', 'Case', 'Lifecycle', 4, true, false, NULL),
  ('case.delete_case', 'Case', 'Lifecycle', 5, true, false, NULL),
  ('case.set_rt_simulation_document_source', 'Case', 'Setup', 6, true, false, NULL),
  ('people.add_existing_user_to_case', 'People and teams', 'Users', 7, true, false, NULL),
  ('people.create_new_user', 'People and teams', 'Users', 8, true, false, NULL),
  ('people.edit_user', 'People and teams', 'Users', 9, true, true, NULL),
  ('people.set_a_users_password', 'People and teams', 'Users', 10, true, true, NULL),
  ('people.set_access_end_date', 'People and teams', 'Users', 11, true, false, NULL),
  ('people.remove_user_from_case', 'People and teams', 'Users', 12, true, false, NULL),
  ('people.create_team', 'People and teams', 'Teams', 13, true, false, NULL),
  ('people.edit_team', 'People and teams', 'Teams', 14, true, true, NULL),
  ('people.move_user_between_teams', 'People and teams', 'Teams', 15, true, true, NULL),
  ('people.delete_team', 'People and teams', 'Teams', 16, true, false, NULL),
  ('access.create_or_copy_role', 'Roles and access', 'Case roles', 17, true, true, NULL),
  ('access.rename_role', 'Roles and access', 'Case roles', 18, true, true, NULL),
  ('access.remove_role', 'Roles and access', 'Case roles', 19, true, true, 'Remove roles created in this case'),
  ('access.edit_role_permissions', 'Roles and access', 'Case roles', 20, true, true, NULL),
  ('access.reset_role_to_default', 'Roles and access', 'Case roles', 21, true, true, NULL),
  ('access.create_and_rename_global_role', 'Roles and access', 'Global roles', 22, true, false, NULL),
  ('access.remove_global_role', 'Roles and access', 'Global roles', 23, true, false, NULL),
  ('access.edit_global_role_template', 'Roles and access', 'Global roles', 24, true, false, NULL),
  ('access.apply_global_role_to_all_cases', 'Roles and access', 'Global roles', 25, true, false, NULL),
  ('access.change_a_users_role', 'Roles and access', 'Person and team', 26, true, true, NULL),
  ('access.change_a_persons_permissions', 'Roles and access', 'Person and team', 27, true, true, NULL),
  ('access.reset_a_person_to_role', 'Roles and access', 'Person and team', 28, true, true, NULL),
  ('access.change_a_teams_permissions', 'Roles and access', 'Person and team', 29, true, false, NULL),
  ('access.change_permission_switches', 'Roles and access', 'Switches', 30, true, true, NULL),
  ('access.view_refusal_log', 'Roles and access', 'Switches', 31, true, false, NULL),
  ('access.share_bundles_and_files_with_teams', 'Roles and access', 'Sharing', 32, true, true, NULL),
  ('access.remove_team_access', 'Roles and access', 'Sharing', 33, true, true, NULL),
  ('access.share_facts_and_doclinks', 'Roles and access', 'Sharing', 34, true, true, NULL),
  ('access.share_document_by_link', 'Roles and access', 'Sharing', 35, true, true, NULL),
  ('access.send_quick_view_invitation', 'Roles and access', 'Sharing', 36, true, false, NULL),
  ('access.edit_own_profile', 'Roles and access', 'Profile', 37, true, true, NULL),
  ('docs.view_bundles_and_files', 'Documents', 'Bundles and files', 38, true, true, NULL),
  ('docs.open_preview', 'Documents', 'Bundles and files', 39, true, false, NULL),
  ('docs.download_files', 'Documents', 'Bundles and files', 40, true, true, NULL),
  ('docs.download_with_hyperlinked_documents', 'Documents', 'Bundles and files', 41, true, true, NULL),
  ('docs.download_original_file', 'Documents', 'Bundles and files', 42, true, true, NULL),
  ('docs.view_document_properties', 'Documents', 'Document Store', 43, true, true, NULL),
  ('docs.create_folder', 'Documents', 'Document Store', 44, true, true, NULL),
  ('docs.rename_file_or_folder', 'Documents', 'Document Store', 45, true, true, NULL),
  ('docs.edit_file_details', 'Documents', 'Document Store', 46, true, true, NULL),
  ('docs.edit_tab_and_folder_references', 'Documents', 'Document Store', 47, true, true, NULL),
  ('docs.edit_columns_in_bulk', 'Documents', 'Document Store', 48, true, true, NULL),
  ('docs.move_files', 'Documents', 'Document Store', 49, true, true, NULL),
  ('docs.copy_files', 'Documents', 'Document Store', 50, true, true, NULL),
  ('docs.download_tabs_to_excel', 'Documents', 'Tabs in Excel', 51, true, true, NULL),
  ('docs.import_tabs_from_excel', 'Documents', 'Tabs in Excel', 52, true, true, NULL),
  ('docs.upload_files', 'Documents', 'Upload', 53, true, true, NULL),
  ('docs.upload_to_master_bundle', 'Documents', 'Upload', 54, true, true, NULL),
  ('docs.run_ocr_on_upload', 'Documents', 'Upload', 55, true, false, NULL),
  ('docs.replace_duplicate_documents', 'Documents', 'Upload', 56, true, true, NULL),
  ('docs.paginate', 'Documents', 'Pagination', 57, true, true, NULL),
  ('docs.stop_pagination', 'Documents', 'Pagination', 58, true, true, NULL),
  ('docs.auto_hyperlink', 'Documents', 'Pagination', 59, true, true, NULL),
  ('docs.assign_to_private_bundle', 'Documents', 'Private Bundle', 60, true, true, NULL),
  ('docs.create_private_bundle_folder', 'Documents', 'Private Bundle', 61, true, true, NULL),
  ('docs.remove_from_private_bundle', 'Documents', 'Private Bundle', 62, true, true, NULL),
  ('docs.delete_private_bundle_folder', 'Documents', 'Private Bundle', 63, true, true, NULL),
  ('docs.search_documents_and_file_content', 'Documents', 'Search', 64, true, true, NULL),
  ('docs.save_searches', 'Documents', 'Search', 65, true, true, NULL),
  ('docs.print', 'Documents', 'Output', 66, true, true, NULL),
  ('docs.copy_text', 'Documents', 'Output', 67, true, true, NULL),
  ('tr.download_transcript_pdf', 'Documents', 'Transcript', 68, true, true, NULL),
  ('tr.export_transcript_to_word', 'Documents', 'Transcript', 69, true, true, NULL),
  ('tr.print_transcript_as_pdf', 'Documents', 'Transcript', 70, true, true, NULL),
  ('tr.print_word_index', 'Documents', 'Transcript', 71, true, true, NULL),
  ('reader.open_documents_in_the_reader', 'Reader and analysis', 'Reader', 72, true, true, NULL),
  ('reader.find_in_document', 'Reader and analysis', 'Reader', 73, true, true, NULL),
  ('reader.compare_documents', 'Reader and analysis', 'Reader', 74, true, true, NULL),
  ('reader.open_adjacent_documents', 'Reader and analysis', 'Reader', 75, true, true, NULL),
  ('reader.follow_hyperlinks', 'Reader and analysis', 'Reader', 76, true, true, NULL),
  ('reader.view_document_associations', 'Reader and analysis', 'Reader', 77, true, true, NULL),
  ('reader.draw_and_highlight_marks', 'Reader and analysis', 'Marks', 78, true, true, NULL),
  ('reader.view_team_marks_in_marknav', 'Reader and analysis', 'Marks', 79, true, true, NULL),
  ('reader.capture_qfact', 'Reader and analysis', 'QFacts', 80, true, true, NULL),
  ('reader.edit_qfact', 'Reader and analysis', 'QFacts', 81, true, true, NULL),
  ('reader.delete_qfact', 'Reader and analysis', 'QFacts', 82, true, true, NULL),
  ('reader.convert_qfact_to_fact', 'Reader and analysis', 'QFacts', 83, true, true, NULL),
  ('reader.change_issues_on_many_qfacts', 'Reader and analysis', 'QFacts', 84, true, true, NULL),
  ('reader.create_fact', 'Reader and analysis', 'Facts', 85, true, true, NULL),
  ('reader.edit_fact', 'Reader and analysis', 'Facts', 86, true, true, NULL),
  ('reader.delete_fact', 'Reader and analysis', 'Facts', 87, true, true, NULL),
  ('reader.set_review_and_dispute_status', 'Reader and analysis', 'Facts', 88, true, true, NULL),
  ('reader.add_fact_links', 'Reader and analysis', 'Facts', 89, true, true, NULL),
  ('reader.comment_on_facts', 'Reader and analysis', 'Facts', 90, true, true, NULL),
  ('reader.create_doclink', 'Reader and analysis', 'DocLinks', 91, true, true, NULL),
  ('reader.open_doclink', 'Reader and analysis', 'DocLinks', 92, true, true, NULL),
  ('reader.delete_doclink', 'Reader and analysis', 'DocLinks', 93, true, true, NULL),
  ('reader.create_claim', 'Reader and analysis', 'Claims and issues', 94, true, true, NULL),
  ('reader.edit_claim', 'Reader and analysis', 'Claims and issues', 95, true, true, NULL),
  ('reader.delete_claim', 'Reader and analysis', 'Claims and issues', 96, true, true, NULL),
  ('reader.create_issue', 'Reader and analysis', 'Claims and issues', 97, true, true, NULL),
  ('reader.edit_issue', 'Reader and analysis', 'Claims and issues', 98, true, true, NULL),
  ('reader.delete_issue', 'Reader and analysis', 'Claims and issues', 99, true, true, NULL),
  ('reader.reorder_claims_and_issues', 'Reader and analysis', 'Claims and issues', 100, true, true, NULL),
  ('reader.pre_select_and_pin_issues', 'Reader and analysis', 'Claims and issues', 101, true, true, NULL),
  ('reader.set_highlight_ranking', 'Reader and analysis', 'Claims and issues', 102, true, true, NULL),
  ('reader.create_group', 'Reader and analysis', 'Private Analysis Groups', 103, true, true, NULL),
  ('reader.rename_group', 'Reader and analysis', 'Private Analysis Groups', 104, true, true, NULL),
  ('reader.delete_group', 'Reader and analysis', 'Private Analysis Groups', 105, true, true, NULL),
  ('reader.put_marks_in_a_group', 'Reader and analysis', 'Private Analysis Groups', 106, true, true, NULL),
  ('work.open_workspace', 'Workspace', 'Access', 107, true, true, NULL),
  ('work.use_advanced_mode', 'Workspace', 'Access', 108, true, true, NULL),
  ('work.save_views_and_templates', 'Workspace', 'Views', 109, true, true, NULL),
  ('work.share_a_view_with_the_case_team', 'Workspace', 'Views', 110, true, true, NULL),
  ('work.delete_views', 'Workspace', 'Views', 111, true, true, NULL),
  ('work.view_tasks', 'Workspace', 'Tasks', 112, true, true, NULL),
  ('work.create_task', 'Workspace', 'Tasks', 113, true, true, NULL),
  ('work.edit_task', 'Workspace', 'Tasks', 114, true, true, NULL),
  ('work.assign_users_to_a_task', 'Workspace', 'Tasks', 115, true, true, NULL),
  ('work.change_task_status', 'Workspace', 'Tasks', 116, true, true, NULL),
  ('work.link_task_to_fact_or_documents', 'Workspace', 'Tasks', 117, true, true, NULL),
  ('work.delete_task', 'Workspace', 'Tasks', 118, true, true, NULL),
  ('work.use_case_prep', 'Workspace', 'Case preparation', 119, true, true, NULL),
  ('work.run_rt_simulation', 'Workspace', 'Case preparation', 120, true, true, NULL),
  ('work.view_case_timeline', 'Workspace', 'Case preparation', 121, true, true, NULL),
  ('work.open_witness_view', 'Workspace', 'Case preparation', 122, true, true, NULL),
  ('rt.view_live_feed', 'Realtime', 'Live feed', 123, true, false, NULL),
  ('rt.quick_mark', 'Realtime', 'Live feed', 124, true, true, NULL),
  ('rt.mark_in_realtime', 'Realtime', 'Live feed', 125, true, true, NULL),
  ('rt.compare_with_another_day', 'Realtime', 'Live feed', 126, true, true, NULL),
  ('rt.search_and_word_index', 'Realtime', 'Live feed', 127, true, true, NULL),
  ('rt.open_referenced_documents', 'Realtime', 'Live feed', 128, true, true, NULL),
  ('rt.start_session', 'Realtime', 'Session control', 129, false, false, NULL),
  ('rt.stop_session', 'Realtime', 'Session control', 130, false, false, NULL),
  ('rt.close_stale_session', 'Realtime', 'Session control', 131, false, false, NULL),
  ('rt.delete_session', 'Realtime', 'Session control', 132, false, false, NULL),
  ('rt.reveal_eclipse_password', 'Realtime', 'Session control', 133, false, false, NULL),
  ('rt.use_direct_cloud', 'Realtime', 'Venue session', 134, false, false, NULL),
  ('rt.split_to_direct_cloud', 'Realtime', 'Venue session', 135, false, false, NULL),
  ('rt.force_close_incomplete_session', 'Realtime', 'Venue session', 136, false, false, NULL),
  ('rt.acknowledge_warnings', 'Realtime', 'Venue session', 137, false, true, NULL),
  ('rt.create_and_edit_transcript_theme', 'Realtime', 'Themes', 138, false, false, NULL),
  ('rt.set_default_theme', 'Realtime', 'Themes', 139, false, false, NULL),
  ('tr.view_transcripts', 'Transcripts', 'Transcripts', 140, false, false, NULL),
  ('tr.open_transcript_index', 'Transcripts', 'Transcripts', 141, false, false, NULL),
  ('tr.duplicate_transcript', 'Transcripts', 'Transcripts', 142, false, false, NULL),
  ('tr.import_transcript', 'Transcripts', 'Production', 143, false, false, NULL),
  ('tr.save_transcript_as_draft', 'Transcripts', 'Production', 144, false, false, NULL),
  ('tr.publish_transcript', 'Transcripts', 'Production', 145, false, false, NULL),
  ('tr.re_publish_transcript', 'Transcripts', 'Production', 146, false, false, NULL),
  ('tr.upload_final_transcript', 'Transcripts', 'Production', 147, false, false, NULL),
  ('tr.delete_transcript', 'Transcripts', 'Production', 148, false, false, NULL),
  ('pres.open_master_index_as_presenter', 'Presentation', 'Presentation', 149, true, true, NULL),
  ('people.view_participants', 'Presentation', 'Participants', 150, true, true, NULL),
  ('people.add_participant', 'Presentation', 'Participants', 151, true, true, NULL),
  ('people.edit_participant', 'Presentation', 'Participants', 152, true, true, NULL),
  ('people.delete_participant', 'Presentation', 'Participants', 153, true, true, NULL),
  ('people.create_role_or_organisation', 'Presentation', 'Participants', 154, true, false, NULL),
  ('people.export_participants', 'Presentation', 'Participants', 155, true, false, NULL),
  ('exp.open_outputs', 'Exports and outputs', 'Case package', 156, true, true, NULL),
  ('exp.prepare_case_package', 'Exports and outputs', 'Case package', 157, true, true, NULL),
  ('exp.burn_marks_into_package_pdfs', 'Exports and outputs', 'Case package', 158, true, true, NULL),
  ('exp.export_master_index', 'Exports and outputs', 'Data exports', 159, true, true, NULL),
  ('exp.export_facts_qfacts_and_doclinks', 'Exports and outputs', 'Data exports', 160, true, true, NULL),
  ('exp.export_tags_and_tasks', 'Exports and outputs', 'Data exports', 161, true, true, NULL),
  ('exp.export_transcript_index', 'Exports and outputs', 'Data exports', 162, true, true, NULL),
  ('exp.marked_pdf', 'Exports and outputs', 'Data exports', 163, true, true, NULL),
  ('exp.export_linked_bundle', 'Exports and outputs', 'Data exports', 164, true, true, NULL),
  ('exp.export_timeline', 'Exports and outputs', 'Data exports', 165, true, true, NULL),
  ('exp.download_output', 'Exports and outputs', 'Manage outputs', 166, true, true, NULL),
  ('exp.regenerate_output', 'Exports and outputs', 'Manage outputs', 167, true, true, NULL),
  ('exp.share_output_link', 'Exports and outputs', 'Manage outputs', 168, true, true, NULL),
  ('exp.delete_output', 'Exports and outputs', 'Manage outputs', 169, true, true, NULL),
  ('exp.delete_all_outputs', 'Exports and outputs', 'Manage outputs', 170, true, true, NULL),
  ('act.view_case_activity', 'Activity and notifications', 'Activity', 171, true, true, NULL),
  ('act.use_notification_inbox', 'Activity and notifications', 'Activity', 172, true, true, NULL),
  ('box.add_venue_box', 'Venue boxes', 'Box management', 173, false, false, NULL),
  ('box.issue_enrolment_code', 'Venue boxes', 'Box management', 174, false, false, NULL),
  ('box.confirm_box_fingerprint', 'Venue boxes', 'Box management', 175, false, false, NULL),
  ('box.quarantine_or_re_approve_box', 'Venue boxes', 'Box management', 176, false, false, NULL),
  ('box.assign_or_remove_case', 'Venue boxes', 'Box management', 177, false, false, NULL),
  ('box.resolve_orphan_sessions', 'Venue boxes', 'Box management', 178, false, false, NULL),
  ('box.revoke_box', 'Venue boxes', 'Box management', 179, false, false, NULL),
  ('box.change_transmitter_settings', 'Venue boxes', 'On the box', 180, false, false, NULL),
  ('box.connect_and_test_transmitter', 'Venue boxes', 'On the box', 181, false, false, NULL),
  ('box.show_reporter_credentials', 'Venue boxes', 'On the box', 182, false, false, NULL),
  ('box.issue_operator_code', 'Venue boxes', 'On the box', 183, false, false, NULL),
  ('box.issue_and_revoke_room_codes', 'Venue boxes', 'On the box', 184, false, false, NULL),
  ('box.download_diagnostics_and_log', 'Venue boxes', 'On the box', 185, false, false, NULL),
  ('box.clear_connectivity_log', 'Venue boxes', 'On the box', 186, false, false, NULL)
  ) AS v(key, heading, grp, ord, g, k, label)
 WHERE c."cKey" = v.key
   AND (c."cShowHeading", c."cShowGroup", c."nShowOrder", c."bShowGlobal", c."bShowCase", c."cCaseLabel")
       IS DISTINCT FROM (v.heading, v.grp, v.ord, v.g, v.k, v.label);

ALTER TABLE public."PermissionCatalogue"
  ALTER COLUMN "cShowHeading" SET NOT NULL,
  ALTER COLUMN "cShowGroup" SET NOT NULL,
  ALTER COLUMN "nShowOrder" SET NOT NULL,
  ALTER COLUMN "bShowGlobal" SET NOT NULL,
  ALTER COLUMN "bShowCase" SET NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS "PermissionCatalogue_nShowOrder_key" ON public."PermissionCatalogue" ("nShowOrder");

-- Changed: et_pm_catalogue answers the six display columns too (same refusal, same rows, same order).
CREATE OR REPLACE FUNCTION public.et_pm_catalogue(parameter json, ref refcursor)
RETURNS refcursor LANGUAGE plpgsql AS $fn$
DECLARE v_actor uuid;
BEGIN
  BEGIN
    v_actor := NULLIF(parameter->>'nMasterid', '')::uuid;
  EXCEPTION WHEN invalid_text_representation THEN v_actor := NULL;
  END;
  IF NOT EXISTS (SELECT 1 FROM public."UserMaster" u WHERE u."nUserid" = v_actor AND u."isAdmin") THEN
    OPEN ref FOR SELECT -1 AS msg, 'Not allowed'::text AS value;
    RETURN ref;
  END IF;
  OPEN ref FOR
    SELECT c."cKey", c."cHeading", c."cGroup", c."cLabel", c."bSensitive", c."nOrder", c."nPMid",
           c."cShowHeading", c."cShowGroup", c."nShowOrder", c."bShowGlobal", c."bShowCase", c."cCaseLabel"
      FROM public."PermissionCatalogue" c
     ORDER BY c."nOrder";
  RETURN ref;
END $fn$;

DO $$
DECLARE n int; h text; o text; b text;
BEGIN
  SELECT count(*), md5(string_agg(c::text, '|' ORDER BY c."nOrder")),
         md5(string_agg(ROW(c."cKey", c."cHeading", c."cGroup", c."cLabel", c."bSensitive", c."nOrder", c."nPMid")::text, '|' ORDER BY c."nOrder"))
    INTO n, h, o FROM public."PermissionCatalogue" c;
  IF n <> 186 OR h IS DISTINCT FROM 'd3c932383d749688a889584361494dd6' OR o IS DISTINCT FROM '548bdc59a601967d9e373c0bc09d0871' THEN
    RAISE EXCEPTION 'Catalogue check: "PermissionCatalogue" holds % rows with hash % (seven old columns: %) after the change (expected 186 rows, hash d3c932383d749688a889584361494dd6, old columns 548bdc59a601967d9e373c0bc09d0871); nothing was changed', n, h, o;
  END IF;
  SELECT md5(btrim(regexp_replace(p.prosrc, '\s+', ' ', 'g'))) INTO b FROM pg_proc p WHERE p.oid = to_regprocedure('public.et_pm_catalogue(json, refcursor)');
  IF b IS DISTINCT FROM 'bf0f7806a4154296b7641152e6c6926e' THEN
    RAISE EXCEPTION 'Catalogue check: et_pm_catalogue has body hash % after the change (expected bf0f7806a4154296b7641152e6c6926e); nothing was changed', b;
  END IF;
END $$;

COMMIT;
