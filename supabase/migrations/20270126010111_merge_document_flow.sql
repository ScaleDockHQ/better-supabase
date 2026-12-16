SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.data_lifecycle_tables()
  RETURNS TABLE (
    subject  text,
    name     text,
    tbl      text,
    col      text,
    purge    boolean,
    omit     text[],
    exported boolean
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select t.subject, t.name, t.tbl, t.col, t.purge,
    t.omit || array(
      select a.attname::text
      from pg_catalog.pg_attribute a
      where a.attrelid = to_regclass(t.tbl)
        and a.attnum > 0
        and not a.attisdropped
        and a.attname ~* 'token|secret|_hash|password|api_key|license_key'
        and a.attname <> t.col
        and not a.attname = any(t.omit)
      order by a.attnum
    ) as omit,
    t.exported
  from (
  select * from (values
    ('user', 'better_supabase.audit_events', '"better_supabase"."audit_events"', 'actor_id', false, array['old_record', 'new_record', 'impersonated_by', 'impersonation_reason', 'support_session_id']::text[], true),
    ('user', 'public.memberships', '"public"."memberships"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.platform_roles', '"better_supabase"."platform_roles"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.profiles', '"better_supabase"."profiles"', 'id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_recipients', '"better_supabase"."notification_recipients"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_subscriptions', '"better_supabase"."notification_subscriptions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_preferences', '"better_supabase"."notification_preferences"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_digests', '"better_supabase"."notification_digests"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_suppressions', '"better_supabase"."notification_suppressions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.user_settings', '"better_supabase"."user_settings"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.usage_history', '"better_supabase"."usage_history"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.flag_overrides', '"better_supabase"."flag_overrides"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.drive_nodes', '"better_supabase"."drive_nodes"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.drive_drives', '"better_supabase"."drive_drives"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.drive_connections', '"better_supabase"."drive_connections"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.guests', '"better_supabase"."guests"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.attachments', '"better_supabase"."attachments"', 'uploaded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.attachment_versions', '"better_supabase"."attachment_versions"', 'uploaded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.scim_users', '"better_supabase"."scim_users"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.enrollment_programs', '"better_supabase"."enrollment_programs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.enrollments', '"better_supabase"."enrollments"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.waitlist_entries', '"better_supabase"."waitlist_entries"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.invite_code_redemptions', '"better_supabase"."invite_code_redemptions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.announcement_dismissals', '"better_supabase"."announcement_dismissals"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.streams', '"better_supabase"."streams"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_runs', '"better_supabase"."workflow_runs"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_schedules', '"better_supabase"."workflow_schedules"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_start_requests', '"better_supabase"."workflow_start_requests"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_definitions', '"better_supabase"."workflow_definitions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_opt_outs', '"better_supabase"."workflow_opt_outs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_definition_grants', '"better_supabase"."workflow_definition_grants"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.inbox_members', '"better_supabase"."inbox_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.inbox_team_members', '"better_supabase"."inbox_team_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.scheduled_inbox_messages', '"better_supabase"."scheduled_inbox_messages"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.inbox_drafts', '"better_supabase"."inbox_drafts"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_projects', '"better_supabase"."ai_projects"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_chats', '"better_supabase"."ai_chats"', 'owner_id', true, array['search_tsv']::text[], true),
    ('user', 'better_supabase.ai_chat_participants', '"better_supabase"."ai_chat_participants"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_chat_links', '"better_supabase"."ai_chat_links"', 'created_by', true, array['salt']::text[], true),
    ('user', 'better_supabase.ai_messages', '"better_supabase"."ai_messages"', 'owner_id', true, array['search_tsv']::text[], true),
    ('user', 'better_supabase.ai_runs', '"better_supabase"."ai_runs"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_tool_approvals', '"better_supabase"."ai_tool_approvals"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_pending_inputs', '"better_supabase"."ai_pending_inputs"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_message_feedback', '"better_supabase"."ai_message_feedback"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_notice_receipts', '"better_supabase"."ai_notice_receipts"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_chat_shares', '"better_supabase"."ai_chat_shares"', 'created_by', true, array['token_hash']::text[], true),
    ('user', 'better_supabase.ai_moderation_events', '"better_supabase"."ai_moderation_events"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_run_steps', '"better_supabase"."ai_run_steps"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_run_events', '"better_supabase"."ai_run_events"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_run_handoffs', '"better_supabase"."ai_run_handoffs"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_sandboxes', '"better_supabase"."ai_sandboxes"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_harness_sessions', '"better_supabase"."ai_harness_sessions"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_files', '"better_supabase"."ai_files"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_documents', '"better_supabase"."ai_documents"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_suggestions', '"better_supabase"."ai_suggestions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.knowledge_documents', '"better_supabase"."knowledge_documents"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.knowledge_feedback', '"better_supabase"."knowledge_feedback"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.knowledge_collection_grants', '"better_supabase"."knowledge_collection_grants"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.memories', '"better_supabase"."memories"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.memory_message_embeddings', '"better_supabase"."memory_message_embeddings"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.agents', '"better_supabase"."agents"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.agent_installs', '"better_supabase"."agent_installs"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.agent_ratings', '"better_supabase"."agent_ratings"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.connector_grants', '"better_supabase"."connector_grants"', 'user_id', true, array['credential_ref']::text[], true),
    ('user', 'better_supabase.connector_sessions', '"better_supabase"."connector_sessions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_scheduled_tasks', '"better_supabase"."ai_scheduled_tasks"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_task_runs', '"better_supabase"."ai_task_runs"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.push_devices', '"better_supabase"."push_devices"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_batches', '"better_supabase"."ai_batches"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.teams', '"better_supabase"."teams"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.team_members', '"better_supabase"."team_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.status_history', '"better_supabase"."status_history"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.share_links', '"better_supabase"."share_links"', 'created_by', true, array['token_hash', 'password_hash']::text[], true),
    ('user', 'better_supabase.reminders', '"better_supabase"."reminders"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.import_runs', '"better_supabase"."import_runs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.subject_members', '"better_supabase"."subject_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.saved_view_preferences', '"better_supabase"."saved_view_preferences"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.bulk_runs', '"better_supabase"."bulk_runs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.calendar_events', '"better_supabase"."calendar_events"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.calendar_attendees', '"better_supabase"."calendar_attendees"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.calendar_working_hours', '"better_supabase"."calendar_working_hours"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.bookings', '"better_supabase"."bookings"', 'customer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.booking_waitlist_entries', '"better_supabase"."booking_waitlist_entries"', 'customer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.booking_pencils', '"better_supabase"."booking_pencils"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.booking_loan_cars', '"better_supabase"."booking_loan_cars"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.versions', '"better_supabase"."versions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.trash_items', '"better_supabase"."trash_items"', 'trashed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.reactions', '"better_supabase"."reactions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.custom_emoji', '"better_supabase"."custom_emoji"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.approval_requests', '"better_supabase"."approval_requests"', 'requested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.approval_decisions', '"better_supabase"."approval_decisions"', 'approver', true, '{}'::text[], true),
    ('user', 'better_supabase.approval_items', '"better_supabase"."approval_items"', 'decided_by', true, '{}'::text[], true),
    ('user', 'better_supabase.approval_links', '"better_supabase"."approval_links"', 'approver', true, array['token_hash']::text[], false),
    ('user', 'better_supabase.approval_policies', '"better_supabase"."approval_policies"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.access_requests', '"better_supabase"."access_requests"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.documents', '"better_supabase"."documents"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.document_updates', '"better_supabase"."document_updates"', 'actor', true, '{}'::text[], true),
    ('user', 'better_supabase.document_suggestions', '"better_supabase"."document_suggestions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.ledger_accounts', '"better_supabase"."ledger_accounts"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.carts', '"better_supabase"."carts"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.forms', '"better_supabase"."forms"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.form_versions', '"better_supabase"."form_versions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.form_submissions', '"better_supabase"."form_submissions"', 'respondent_id', true, '{}'::text[], true),
    ('user', 'better_supabase.signature_requests', '"better_supabase"."signature_requests"', 'requested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.signatures', '"better_supabase"."signatures"', 'signer', true, '{}'::text[], true),
    ('user', 'better_supabase.signature_proofs', '"better_supabase"."signature_proofs"', 'signer', true, '{}'::text[], true),
    ('user', 'better_supabase.time_entries', '"better_supabase"."time_entries"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.timesheets', '"better_supabase"."timesheets"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.identity_links', '"better_supabase"."identity_links"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.identity_link_codes', '"better_supabase"."identity_link_codes"', 'user_id', true, '{}'::text[], false),
    ('user', 'better_supabase.template_schedules', '"better_supabase"."template_schedules"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.deals', '"better_supabase"."deals"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.deal_members', '"better_supabase"."deal_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.application_scorecards', '"better_supabase"."application_scorecards"', 'reviewer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.work_items', '"better_supabase"."work_items"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_item_claims', '"better_supabase"."work_item_claims"', 'holder_id', true, '{}'::text[], false),
    ('user', 'better_supabase.work_item_checklist_items', '"better_supabase"."work_item_checklist_items"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_item_assignees', '"better_supabase"."work_item_assignees"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.pipeline_stage_history', '"better_supabase"."pipeline_stage_history"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.activities', '"better_supabase"."activities"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.quotes', '"better_supabase"."quotes"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.employees', '"better_supabase"."employees"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.employee_private_details', '"better_supabase"."employee_private_details"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.subject_collections', '"better_supabase"."subject_collections"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.collection_favorites', '"better_supabase"."collection_favorites"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.collection_star_folders', '"better_supabase"."collection_star_folders"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.saved_items', '"better_supabase"."saved_items"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_reports', '"better_supabase"."moderation_reports"', 'reporter_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_bans', '"better_supabase"."moderation_bans"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_notices', '"better_supabase"."moderation_notices"', 'notifier_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_flaggers', '"better_supabase"."moderation_flaggers"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_appeals', '"better_supabase"."moderation_appeals"', 'appellant_id', true, '{}'::text[], true),
    ('user', 'better_supabase.reviews', '"better_supabase"."reviews"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.leave_requests', '"better_supabase"."leave_requests"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.assets', '"better_supabase"."assets"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.asset_vehicle_reports', '"better_supabase"."asset_vehicle_reports"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.score_models', '"better_supabase"."score_models"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.score_model_versions', '"better_supabase"."score_model_versions"', 'saved_by', true, '{}'::text[], true),
    ('user', 'better_supabase.passes', '"better_supabase"."passes"', 'holder_id', true, '{}'::text[], true),
    ('user', 'better_supabase.hours_cards', '"better_supabase"."hours_cards"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.hours_approvals', '"better_supabase"."hours_approvals"', 'requested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.leases', '"better_supabase"."leases"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.expense_reports', '"better_supabase"."expense_reports"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.pledges', '"better_supabase"."pledges"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.donations', '"better_supabase"."donations"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_orders', '"better_supabase"."work_orders"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.dispatch_routes', '"better_supabase"."dispatch_routes"', 'technician_id', true, '{}'::text[], true),
    ('user', 'better_supabase.dispatch_bookings', '"better_supabase"."dispatch_bookings"', 'technician_id', true, '{}'::text[], true),
    ('user', 'better_supabase.dispatch_booking_journals', '"better_supabase"."dispatch_booking_journals"', 'recorded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_order_postings', '"better_supabase"."work_order_postings"', 'posted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.dispatch_route_proposals', '"better_supabase"."dispatch_route_proposals"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_order_parts', '"better_supabase"."work_order_parts"', 'recorded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.shipments', '"better_supabase"."shipments"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.contracts', '"better_supabase"."contracts"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.contract_coverages', '"better_supabase"."contract_coverages"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.control_evidence', '"better_supabase"."control_evidence"', 'collected_by', true, '{}'::text[], true),
    ('user', 'better_supabase.incident_updates', '"better_supabase"."incident_updates"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.incident_regulatory_filings', '"better_supabase"."incident_regulatory_filings"', 'submitted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.courses', '"better_supabase"."courses"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.course_lesson_progress', '"better_supabase"."course_lesson_progress"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.course_certificates', '"better_supabase"."course_certificates"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.conversations', '"better_supabase"."conversations"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.conversation_members', '"better_supabase"."conversation_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.messages', '"better_supabase"."messages"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.message_edits', '"better_supabase"."message_edits"', 'edited_by', true, '{}'::text[], true),
    ('user', 'better_supabase.thread_reads', '"better_supabase"."thread_reads"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.channels', '"better_supabase"."channels"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.mail_accounts', '"better_supabase"."mail_accounts"', 'user_id', true, array['credential_ref']::text[], true),
    ('user', 'better_supabase.assignment_queue_members', '"better_supabase"."assignment_queue_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.sequences', '"better_supabase"."sequences"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.post_boards', '"better_supabase"."post_boards"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.posts', '"better_supabase"."posts"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.content_entries', '"better_supabase"."content_entries"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.risk_assessments', '"better_supabase"."risk_assessments"', 'assessed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.shift_assignments', '"better_supabase"."shift_assignments"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.shift_swaps', '"better_supabase"."shift_swaps"', 'from_id', true, '{}'::text[], true),
    ('user', 'better_supabase.shift_availability', '"better_supabase"."shift_availability"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.acknowledgements', '"better_supabase"."acknowledgements"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.acknowledgement_notices', '"better_supabase"."acknowledgement_notices"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.consent_signals', '"better_supabase"."consent_signals"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.observations', '"better_supabase"."observations"', 'performer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.care_plan_evaluations', '"better_supabase"."care_plan_evaluations"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.inspection_members', '"better_supabase"."inspection_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.meeting_attendees', '"better_supabase"."meeting_attendees"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.payroll_lines', '"better_supabase"."payroll_lines"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.maintenance_meter_readings', '"better_supabase"."maintenance_meter_readings"', 'read_by', true, '{}'::text[], true),
    ('user', 'better_supabase.maintenance_calibrations', '"better_supabase"."maintenance_calibrations"', 'performed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.warranty_claims', '"better_supabase"."warranty_claims"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.warranty_claim_feedback', '"better_supabase"."warranty_claim_feedback"', 'recorded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.warranty_claim_credits', '"better_supabase"."warranty_claim_credits"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.dam_usage_rights', '"better_supabase"."dam_usage_rights"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.lims_samples', '"better_supabase"."lims_samples"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.lims_results', '"better_supabase"."lims_results"', 'tested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.appraisal_cycles', '"better_supabase"."appraisal_cycles"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.appraisals', '"better_supabase"."appraisals"', 'appraisee_id', true, '{}'::text[], true),
    ('user', 'better_supabase.appraisal_reviews', '"better_supabase"."appraisal_reviews"', 'reviewer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.appraisal_calibrations', '"better_supabase"."appraisal_calibrations"', 'calibrated_by', true, '{}'::text[], true),
    ('user', 'better_supabase.pick_waves', '"better_supabase"."pick_waves"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.pick_lists', '"better_supabase"."pick_lists"', 'assignee_id', true, '{}'::text[], true),
    ('user', 'better_supabase.tyre_sets', '"better_supabase"."tyre_sets"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.rfqs', '"better_supabase"."rfqs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.rfq_quotes', '"better_supabase"."rfq_quotes"', 'submitted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.till_sessions', '"better_supabase"."till_sessions"', 'opened_by', true, '{}'::text[], true),
    ('user', 'better_supabase.till_movements', '"better_supabase"."till_movements"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.till_counts', '"better_supabase"."till_counts"', 'counted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.till_deposits', '"better_supabase"."till_deposits"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.care_alerts', '"better_supabase"."care_alerts"', 'decided_by', true, '{}'::text[], true),
    ('user', 'better_supabase.periods', '"better_supabase"."periods"', 'closed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.deadlines', '"better_supabase"."deadlines"', 'satisfied_by', true, '{}'::text[], true),
    ('user', 'better_supabase.commission_payout_assignments', '"better_supabase"."commission_payout_assignments"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.commission_clawbacks', '"better_supabase"."commission_clawbacks"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.commission_assignments', '"better_supabase"."commission_assignments"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.commissions', '"better_supabase"."commissions"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.commission_statements', '"better_supabase"."commission_statements"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.referral_codes', '"better_supabase"."referral_codes"', 'referrer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.referrals', '"better_supabase"."referrals"', 'referrer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.prescriptions', '"better_supabase"."prescriptions"', 'prescriber_id', true, '{}'::text[], true),
    ('user', 'better_supabase.checkout_sessions', '"better_supabase"."checkout_sessions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.agent_mandates', '"better_supabase"."agent_mandates"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.advisory_products', '"better_supabase"."advisory_products"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.vex_statements', '"better_supabase"."vex_statements"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.advisories', '"better_supabase"."advisories"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.record_shares', '"better_supabase"."record_shares"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.rentals', '"better_supabase"."rentals"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.financing_agreements', '"better_supabase"."financing_agreements"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.subscriptions', '"better_supabase"."subscriptions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.value_wallets', '"better_supabase"."value_wallets"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.lifecycle_documents', '"better_supabase"."lifecycle_documents"', 'submitted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.payments', '"better_supabase"."payments"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.payment_refunds', '"better_supabase"."payment_refunds"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.payment_methods', '"better_supabase"."payment_methods"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.payment_mandates', '"better_supabase"."payment_mandates"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.document_links', '"better_supabase"."document_links"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.document_closures', '"better_supabase"."document_closures"', 'closed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.letterheads', '"better_supabase"."letterheads"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.print_formats', '"better_supabase"."print_formats"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.printed_documents', '"better_supabase"."printed_documents"', 'printed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.reports', '"better_supabase"."reports"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.report_dashboards', '"better_supabase"."report_dashboards"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.report_exports', '"better_supabase"."report_exports"', 'requested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.campaigns', '"better_supabase"."campaigns"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.campaign_suppressions', '"better_supabase"."campaign_suppressions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.calls', '"better_supabase"."calls"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.row_scopes', '"better_supabase"."row_scopes"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.attendance_records', '"better_supabase"."attendance_records"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.sick_leave_cases', '"better_supabase"."sick_leave_cases"', 'reported_by', true, '{}'::text[], true),
    ('user', 'better_supabase.time_rule_profiles', '"better_supabase"."time_rule_profiles"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.time_rule_runs', '"better_supabase"."time_rule_runs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.project_budgets', '"better_supabase"."project_budgets"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.project_change_orders', '"better_supabase"."project_change_orders"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.connections', '"better_supabase"."connections"', 'user_id', true, array['refresh_claim', 'credential_ref']::text[], true),
    ('organization', 'better_supabase.audit_events', '"better_supabase"."audit_events"', 'tenant_id', false, array['old_record', 'new_record', 'impersonated_by', 'impersonation_reason', 'support_session_id']::text[], true),
    ('organization', 'public.memberships', '"public"."memberships"', 'organization_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invitations', '"better_supabase"."invitations"', 'tenant_id', true, array['token_hash']::text[], true),
    ('organization', 'better_supabase.sign_in_policies', '"better_supabase"."sign_in_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.permission_overrides', '"better_supabase"."permission_overrides"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.support_sessions', '"better_supabase"."support_sessions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.support_requests', '"better_supabase"."support_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.outbox_events', '"better_supabase"."outbox_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_events', '"better_supabase"."notification_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_recipients', '"better_supabase"."notification_recipients"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_deliveries', '"better_supabase"."notification_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_delivery_events', '"better_supabase"."notification_delivery_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_subscriptions', '"better_supabase"."notification_subscriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_preferences', '"better_supabase"."notification_preferences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_digests', '"better_supabase"."notification_digests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.webhook_endpoints', '"better_supabase"."webhook_endpoints"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.webhook_endpoint_secrets', '"better_supabase"."webhook_endpoint_secrets"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.webhook_deliveries', '"better_supabase"."webhook_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incoming_webhooks', '"better_supabase"."incoming_webhooks"', 'tenant', true, array['token_hash', 'secret', 'secret_id', 'previous_secret', 'previous_secret_id']::text[], true),
    ('organization', 'better_supabase.api_keys', '"better_supabase"."api_keys"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.organization_settings', '"better_supabase"."organization_settings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_counters', '"better_supabase"."usage_counters"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_events', '"better_supabase"."usage_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_history', '"better_supabase"."usage_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_distinct', '"better_supabase"."usage_distinct"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_billed_periods', '"better_supabase"."usage_billed_periods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_quotas', '"better_supabase"."usage_quotas"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_native_subscriptions', '"better_supabase"."billing_native_subscriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_customers', '"better_supabase"."billing_customers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_subscriptions', '"better_supabase"."billing_subscriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.flag_overrides', '"better_supabase"."flag_overrides"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_nodes', '"better_supabase"."drive_nodes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_grants', '"better_supabase"."drive_grants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_drives', '"better_supabase"."drive_drives"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_drive_grants', '"better_supabase"."drive_drive_grants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_connections', '"better_supabase"."drive_connections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_node_texts', '"better_supabase"."drive_node_texts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.guests', '"better_supabase"."guests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.guest_grants', '"better_supabase"."guest_grants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.comment_tasks', '"better_supabase"."comment_tasks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.attachments', '"better_supabase"."attachments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.attachment_document_types', '"better_supabase"."attachment_document_types"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.attachment_versions', '"better_supabase"."attachment_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.retention_policies', '"better_supabase"."retention_policies"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.retention_log', '"better_supabase"."retention_log"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.data_subject_requests', '"better_supabase"."data_subject_requests"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.fiscal_retention_settings', '"better_supabase"."fiscal_retention_settings"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.fiscal_retained', '"better_supabase"."fiscal_retained"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.fiscal_archive', '"better_supabase"."fiscal_archive"', 'tenant_id', false, '{}'::text[], false),
    ('organization', 'better_supabase.sso_domains', '"better_supabase"."sso_domains"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sso_providers', '"better_supabase"."sso_providers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scim_users', '"better_supabase"."scim_users"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scim_groups', '"better_supabase"."scim_groups"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scim_group_roles', '"better_supabase"."scim_group_roles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.enrollment_programs', '"better_supabase"."enrollment_programs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.enrollments', '"better_supabase"."enrollments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.enrollment_steps', '"better_supabase"."enrollment_steps"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invite_codes', '"better_supabase"."invite_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.streams', '"better_supabase"."streams"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_runs', '"better_supabase"."workflow_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_schedules', '"better_supabase"."workflow_schedules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_start_requests', '"better_supabase"."workflow_start_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_definitions', '"better_supabase"."workflow_definitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_opt_outs', '"better_supabase"."workflow_opt_outs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_credentials', '"better_supabase"."workflow_credentials"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.chat_installations', '"better_supabase"."chat_installations"', 'tenant_id', false, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.inboxes', '"better_supabase"."inboxes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_teams', '"better_supabase"."inbox_teams"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_conversations', '"better_supabase"."inbox_conversations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_conversation_events', '"better_supabase"."inbox_conversation_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_message_details', '"better_supabase"."inbox_message_details"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_message_deliveries', '"better_supabase"."inbox_message_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_inbound_events', '"better_supabase"."inbox_inbound_events"', 'tenant_id', true, array['headers']::text[], true),
    ('organization', 'better_supabase.inbox_message_templates', '"better_supabase"."inbox_message_templates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scheduled_inbox_messages', '"better_supabase"."scheduled_inbox_messages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_drafts', '"better_supabase"."inbox_drafts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_projects', '"better_supabase"."ai_projects"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_chats', '"better_supabase"."ai_chats"', 'tenant_id', true, array['search_tsv']::text[], true),
    ('organization', 'better_supabase.ai_runs', '"better_supabase"."ai_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_tool_approvals', '"better_supabase"."ai_tool_approvals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_tool_policies', '"better_supabase"."ai_tool_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_moderation_events', '"better_supabase"."ai_moderation_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_run_events', '"better_supabase"."ai_run_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_run_handoffs', '"better_supabase"."ai_run_handoffs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_sandboxes', '"better_supabase"."ai_sandboxes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_files', '"better_supabase"."ai_files"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_documents', '"better_supabase"."ai_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_documents', '"better_supabase"."knowledge_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_document_reviews', '"better_supabase"."knowledge_document_reviews"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_feedback', '"better_supabase"."knowledge_feedback"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_collections', '"better_supabase"."knowledge_collections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_collection_grants', '"better_supabase"."knowledge_collection_grants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.memories', '"better_supabase"."memories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.memory_message_embeddings', '"better_supabase"."memory_message_embeddings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.agents', '"better_supabase"."agents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.agent_installs', '"better_supabase"."agent_installs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.agent_versions', '"better_supabase"."agent_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.connector_servers', '"better_supabase"."connector_servers"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.connector_grants', '"better_supabase"."connector_grants"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.ai_scheduled_tasks', '"better_supabase"."ai_scheduled_tasks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_task_runs', '"better_supabase"."ai_task_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_cache_entries', '"better_supabase"."ai_cache_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_provider_keys', '"better_supabase"."ai_provider_keys"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.ai_batches', '"better_supabase"."ai_batches"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_batch_items', '"better_supabase"."ai_batch_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.number_sequences', '"better_supabase"."number_sequences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.number_rules', '"better_supabase"."number_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.teams', '"better_supabase"."teams"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.team_members', '"better_supabase"."team_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tags', '"better_supabase"."tags"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.taggings', '"better_supabase"."taggings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.status_history', '"better_supabase"."status_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.status_stages', '"better_supabase"."status_stages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subject_lifecycles', '"better_supabase"."subject_lifecycles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.field_definitions', '"better_supabase"."field_definitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.field_values', '"better_supabase"."field_values"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.share_links', '"better_supabase"."share_links"', 'tenant_id', true, array['token_hash', 'password_hash']::text[], true),
    ('organization', 'better_supabase.recurrence_rules', '"better_supabase"."recurrence_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reminders', '"better_supabase"."reminders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.import_runs', '"better_supabase"."import_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.import_records', '"better_supabase"."import_records"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.import_chunks', '"better_supabase"."import_chunks"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.import_pulls', '"better_supabase"."import_pulls"', 'tenant_id', true, array['claim']::text[], true),
    ('organization', 'better_supabase.import_mappings', '"better_supabase"."import_mappings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.import_dry_run_keys', '"better_supabase"."import_dry_run_keys"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subject_members', '"better_supabase"."subject_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shared_views', '"better_supabase"."shared_views"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.saved_view_preferences', '"better_supabase"."saved_view_preferences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.relations', '"better_supabase"."relations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bulk_runs', '"better_supabase"."bulk_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.products', '"better_supabase"."products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_options', '"better_supabase"."product_options"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_option_values', '"better_supabase"."product_option_values"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_variants', '"better_supabase"."product_variants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_variant_values', '"better_supabase"."product_variant_values"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_price_lists', '"better_supabase"."catalog_price_lists"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_prices', '"better_supabase"."product_prices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_categories', '"better_supabase"."catalog_categories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_categories', '"better_supabase"."product_categories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_collections', '"better_supabase"."product_collections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.collection_products', '"better_supabase"."collection_products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_storefronts', '"better_supabase"."catalog_storefronts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_channels', '"better_supabase"."catalog_channels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_channel_products', '"better_supabase"."catalog_channel_products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_translations', '"better_supabase"."product_translations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_variant_translations', '"better_supabase"."product_variant_translations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_media', '"better_supabase"."product_media"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_identifiers', '"better_supabase"."product_identifiers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_relations', '"better_supabase"."product_relations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.supplier_items', '"better_supabase"."supplier_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.supplier_item_mappings', '"better_supabase"."supplier_item_mappings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.discount_groups', '"better_supabase"."discount_groups"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.discount_group_parties', '"better_supabase"."discount_group_parties"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.discount_rules', '"better_supabase"."discount_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.search_documents', '"better_supabase"."search_documents"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.metric_points', '"better_supabase"."metric_points"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.calendars', '"better_supabase"."calendars"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calendar_events', '"better_supabase"."calendar_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calendar_attendees', '"better_supabase"."calendar_attendees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calendar_event_alarms', '"better_supabase"."calendar_event_alarms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calendar_working_hours', '"better_supabase"."calendar_working_hours"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_resources', '"better_supabase"."booking_resources"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_availability', '"better_supabase"."booking_availability"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_exceptions', '"better_supabase"."booking_exceptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_services', '"better_supabase"."booking_services"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bookings', '"better_supabase"."bookings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_seats', '"better_supabase"."booking_seats"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_resource_links', '"better_supabase"."booking_resource_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_policies', '"better_supabase"."booking_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_charges', '"better_supabase"."booking_charges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_waitlist_entries', '"better_supabase"."booking_waitlist_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_pencils', '"better_supabase"."booking_pencils"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_loan_cars', '"better_supabase"."booking_loan_cars"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.versions', '"better_supabase"."versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.trash_items', '"better_supabase"."trash_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reactions', '"better_supabase"."reactions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reaction_scores', '"better_supabase"."reaction_scores"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.custom_emoji', '"better_supabase"."custom_emoji"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.approval_requests', '"better_supabase"."approval_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.approval_decisions', '"better_supabase"."approval_decisions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.approval_items', '"better_supabase"."approval_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.approval_links', '"better_supabase"."approval_links"', 'tenant_id', true, array['token_hash']::text[], false),
    ('organization', 'better_supabase.approval_policies', '"better_supabase"."approval_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.access_requests', '"better_supabase"."access_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.documents', '"better_supabase"."documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_updates', '"better_supabase"."document_updates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_snapshots', '"better_supabase"."document_snapshots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_suggestions', '"better_supabase"."document_suggestions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_accounts', '"better_supabase"."ledger_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_transactions', '"better_supabase"."ledger_transactions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_entries', '"better_supabase"."ledger_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_balances', '"better_supabase"."ledger_balances"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_holds', '"better_supabase"."ledger_holds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inventory_locations', '"better_supabase"."inventory_locations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_levels', '"better_supabase"."stock_levels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_reservations', '"better_supabase"."stock_reservations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_transfers', '"better_supabase"."stock_transfers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_transfer_lines', '"better_supabase"."stock_transfer_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_orders', '"better_supabase"."purchase_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_order_lines', '"better_supabase"."purchase_order_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_order_tax_lines', '"better_supabase"."purchase_order_tax_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_requisitions', '"better_supabase"."purchase_requisitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_requisition_lines', '"better_supabase"."purchase_requisition_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inventory_receipts', '"better_supabase"."inventory_receipts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inventory_receipt_lines', '"better_supabase"."inventory_receipt_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_items', '"better_supabase"."stock_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_bins', '"better_supabase"."stock_bins"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_lots', '"better_supabase"."stock_lots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_serials', '"better_supabase"."stock_serials"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_buckets', '"better_supabase"."stock_buckets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_allocations', '"better_supabase"."stock_allocations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_counts', '"better_supabase"."stock_counts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_count_lines', '"better_supabase"."stock_count_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.carts', '"better_supabase"."carts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.cart_lines', '"better_supabase"."cart_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_shipping_rates', '"better_supabase"."order_shipping_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.orders', '"better_supabase"."orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_lines', '"better_supabase"."order_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_payments', '"better_supabase"."order_payments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_fulfillments', '"better_supabase"."order_fulfillments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_fulfillment_lines', '"better_supabase"."order_fulfillment_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_returns', '"better_supabase"."order_returns"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_return_lines', '"better_supabase"."order_return_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_refunds', '"better_supabase"."order_refunds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.promotions', '"better_supabase"."promotions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.promotion_codes', '"better_supabase"."promotion_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.cart_promotion_codes', '"better_supabase"."cart_promotion_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.promotion_redemptions', '"better_supabase"."promotion_redemptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_discounts', '"better_supabase"."document_discounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.forms', '"better_supabase"."forms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.form_versions', '"better_supabase"."form_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.form_submissions', '"better_supabase"."form_submissions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.form_answer_keys', '"better_supabase"."form_answer_keys"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.signature_requests', '"better_supabase"."signature_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.signatures', '"better_supabase"."signatures"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.signature_proofs', '"better_supabase"."signature_proofs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_entries', '"better_supabase"."time_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.timesheets', '"better_supabase"."timesheets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.service_principals', '"better_supabase"."service_principals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.templates', '"better_supabase"."templates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.template_applications', '"better_supabase"."template_applications"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.template_schedules', '"better_supabase"."template_schedules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.template_schedule_runs', '"better_supabase"."template_schedule_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.case_kinds', '"better_supabase"."case_kinds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.cases', '"better_supabase"."cases"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.case_actions', '"better_supabase"."case_actions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deals', '"better_supabase"."deals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deal_contacts', '"better_supabase"."deal_contacts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deal_members', '"better_supabase"."deal_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deal_lines', '"better_supabase"."deal_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.job_openings', '"better_supabase"."job_openings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.applications', '"better_supabase"."applications"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.application_scorecards', '"better_supabase"."application_scorecards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.interviews', '"better_supabase"."interviews"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.job_knockout_questions', '"better_supabase"."job_knockout_questions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.application_knockout_answers', '"better_supabase"."application_knockout_answers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.application_retention', '"better_supabase"."application_retention"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_items', '"better_supabase"."work_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_item_claims', '"better_supabase"."work_item_claims"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.work_item_specification_lines', '"better_supabase"."work_item_specification_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_item_material_lines', '"better_supabase"."work_item_material_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_item_checklist_items', '"better_supabase"."work_item_checklist_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_item_assignees', '"better_supabase"."work_item_assignees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_projects', '"better_supabase"."work_projects"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.iterations', '"better_supabase"."iterations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.milestones', '"better_supabase"."milestones"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.iteration_cadences', '"better_supabase"."iteration_cadences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.iteration_snapshots', '"better_supabase"."iteration_snapshots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pipelines', '"better_supabase"."pipelines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pipeline_stages', '"better_supabase"."pipeline_stages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pipeline_transitions', '"better_supabase"."pipeline_transitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pipeline_stage_history', '"better_supabase"."pipeline_stage_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.companies', '"better_supabase"."companies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.people', '"better_supabase"."people"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.company_people', '"better_supabase"."company_people"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_terms', '"better_supabase"."payment_terms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_delivery_preferences', '"better_supabase"."document_delivery_preferences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.person_identities', '"better_supabase"."person_identities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.party_locations', '"better_supabase"."party_locations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.party_bank_accounts', '"better_supabase"."party_bank_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.party_channels', '"better_supabase"."party_channels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.activities', '"better_supabase"."activities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.activity_subjects', '"better_supabase"."activity_subjects"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_alternative_sets', '"better_supabase"."quote_alternative_sets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_alternatives', '"better_supabase"."quote_alternatives"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_line_groups', '"better_supabase"."quote_line_groups"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_line_terms', '"better_supabase"."quote_line_terms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quotes', '"better_supabase"."quotes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_lines', '"better_supabase"."quote_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_versions', '"better_supabase"."quote_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_version_lines', '"better_supabase"."quote_version_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_tax_lines', '"better_supabase"."quote_tax_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoices', '"better_supabase"."invoices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_lines', '"better_supabase"."invoice_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_charges', '"better_supabase"."invoice_charges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_dunning_levels', '"better_supabase"."invoice_dunning_levels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_dunning_runs', '"better_supabase"."invoice_dunning_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_dunning_run_items', '"better_supabase"."invoice_dunning_run_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_dunning_history', '"better_supabase"."invoice_dunning_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_allocations', '"better_supabase"."invoice_allocations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_open_items', '"better_supabase"."invoice_open_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_line_sources', '"better_supabase"."invoice_line_sources"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_approval_levels', '"better_supabase"."invoice_approval_levels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_approvals', '"better_supabase"."invoice_approvals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.e_invoice_endpoints', '"better_supabase"."e_invoice_endpoints"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.e_invoice_deliveries', '"better_supabase"."e_invoice_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sla_policies', '"better_supabase"."sla_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sla_calendars', '"better_supabase"."sla_calendars"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sla_escalations', '"better_supabase"."sla_escalations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sla_clocks', '"better_supabase"."sla_clocks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.goals', '"better_supabase"."goals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.employees', '"better_supabase"."employees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.employee_private_details', '"better_supabase"."employee_private_details"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.employee_contracts', '"better_supabase"."employee_contracts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subject_collections', '"better_supabase"."subject_collections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subject_collection_entries', '"better_supabase"."subject_collection_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.collection_favorites', '"better_supabase"."collection_favorites"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.collection_star_folders', '"better_supabase"."collection_star_folders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.saved_items', '"better_supabase"."saved_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hostnames', '"better_supabase"."hostnames"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_items', '"better_supabase"."moderation_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_reports', '"better_supabase"."moderation_reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_actions', '"better_supabase"."moderation_actions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_bans', '"better_supabase"."moderation_bans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_statements', '"better_supabase"."moderation_statements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_notices', '"better_supabase"."moderation_notices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_flaggers', '"better_supabase"."moderation_flaggers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_appeals', '"better_supabase"."moderation_appeals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reviews', '"better_supabase"."reviews"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.review_stats', '"better_supabase"."review_stats"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.leave_types', '"better_supabase"."leave_types"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.leave_requests', '"better_supabase"."leave_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.automations', '"better_supabase"."automations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.automation_versions', '"better_supabase"."automation_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.automation_evaluations', '"better_supabase"."automation_evaluations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.automation_occurrences', '"better_supabase"."automation_occurrences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_locations', '"better_supabase"."asset_locations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.assets', '"better_supabase"."assets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_assignments', '"better_supabase"."asset_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_vehicles', '"better_supabase"."asset_vehicles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_vehicle_reports', '"better_supabase"."asset_vehicle_reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_depreciations', '"better_supabase"."asset_depreciations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.score_models', '"better_supabase"."score_models"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.score_model_versions', '"better_supabase"."score_model_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scores', '"better_supabase"."scores"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.passes', '"better_supabase"."passes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pass_check_ins', '"better_supabase"."pass_check_ins"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rates', '"better_supabase"."time_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_invoice_entries', '"better_supabase"."time_invoice_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hours_cards', '"better_supabase"."hours_cards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hours_card_debits', '"better_supabase"."hours_card_debits"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hours_approvals', '"better_supabase"."hours_approvals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hours_approval_entries', '"better_supabase"."hours_approval_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_charge_rules', '"better_supabase"."billing_charge_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_charges', '"better_supabase"."billing_charges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.leases', '"better_supabase"."leases"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lease_charges', '"better_supabase"."lease_charges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.expense_categories', '"better_supabase"."expense_categories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.expense_reports', '"better_supabase"."expense_reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.expense_lines', '"better_supabase"."expense_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.donation_funds', '"better_supabase"."donation_funds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pledges', '"better_supabase"."pledges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.donation_receipts', '"better_supabase"."donation_receipts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.donations', '"better_supabase"."donations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_orders', '"better_supabase"."work_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_routes', '"better_supabase"."dispatch_routes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_route_stops', '"better_supabase"."dispatch_route_stops"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_bookings', '"better_supabase"."dispatch_bookings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_booking_journals', '"better_supabase"."dispatch_booking_journals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_order_postings', '"better_supabase"."work_order_postings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_route_proposals', '"better_supabase"."dispatch_route_proposals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_order_phases', '"better_supabase"."work_order_phases"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_order_dependencies', '"better_supabase"."work_order_dependencies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_order_parts', '"better_supabase"."work_order_parts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shipments', '"better_supabase"."shipments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shipment_packages', '"better_supabase"."shipment_packages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shipment_tracking_events', '"better_supabase"."shipment_tracking_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shipment_lines', '"better_supabase"."shipment_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.intrastat_lines', '"better_supabase"."intrastat_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.contracts', '"better_supabase"."contracts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.contract_obligations', '"better_supabase"."contract_obligations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.contract_coverages', '"better_supabase"."contract_coverages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.control_frameworks', '"better_supabase"."control_frameworks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.controls', '"better_supabase"."controls"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.control_evidence', '"better_supabase"."control_evidence"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.evidence_tasks', '"better_supabase"."evidence_tasks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.compliance_policies', '"better_supabase"."compliance_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_status_components', '"better_supabase"."incident_status_components"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_status_component_history', '"better_supabase"."incident_status_component_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incidents', '"better_supabase"."incidents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_updates', '"better_supabase"."incident_updates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_impacts', '"better_supabase"."incident_impacts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_postmortems', '"better_supabase"."incident_postmortems"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_postmortem_actions', '"better_supabase"."incident_postmortem_actions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_regulatory_profiles', '"better_supabase"."incident_regulatory_profiles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_regulatory_filings', '"better_supabase"."incident_regulatory_filings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_status_pages', '"better_supabase"."incident_status_pages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.courses', '"better_supabase"."courses"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.course_modules', '"better_supabase"."course_modules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.course_lessons', '"better_supabase"."course_lessons"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.course_lesson_progress', '"better_supabase"."course_lesson_progress"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.course_certificates', '"better_supabase"."course_certificates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.conversations', '"better_supabase"."conversations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.conversation_members', '"better_supabase"."conversation_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.messages', '"better_supabase"."messages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.message_edits', '"better_supabase"."message_edits"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.thread_reads', '"better_supabase"."thread_reads"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.message_record_mentions', '"better_supabase"."message_record_mentions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.thread_summaries', '"better_supabase"."thread_summaries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.channels', '"better_supabase"."channels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.timeline_entries', '"better_supabase"."timeline_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_accounts', '"better_supabase"."mail_accounts"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.mail_threads', '"better_supabase"."mail_threads"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_messages', '"better_supabase"."mail_messages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_tracked_links', '"better_supabase"."mail_tracked_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_tracking_events', '"better_supabase"."mail_tracking_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_thread_subjects', '"better_supabase"."mail_thread_subjects"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.segments', '"better_supabase"."segments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.segment_members', '"better_supabase"."segment_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.assignment_queues', '"better_supabase"."assignment_queues"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.assignment_queue_members', '"better_supabase"."assignment_queue_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.assignments', '"better_supabase"."assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.enrichments', '"better_supabase"."enrichments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.forecast_snapshots', '"better_supabase"."forecast_snapshots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.forecast_snapshot_deals', '"better_supabase"."forecast_snapshot_deals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.field_changes', '"better_supabase"."field_changes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sequences', '"better_supabase"."sequences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lead_score_checks', '"better_supabase"."lead_score_checks"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.post_boards', '"better_supabase"."post_boards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.posts', '"better_supabase"."posts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.content_entries', '"better_supabase"."content_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.qualification_types', '"better_supabase"."qualification_types"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.qualification_requirements', '"better_supabase"."qualification_requirements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.qualifications', '"better_supabase"."qualifications"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.risk_matrices', '"better_supabase"."risk_matrices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.risks', '"better_supabase"."risks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.risk_assessments', '"better_supabase"."risk_assessments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shift_templates', '"better_supabase"."shift_templates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shifts', '"better_supabase"."shifts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shift_assignments', '"better_supabase"."shift_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shift_swaps', '"better_supabase"."shift_swaps"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shift_availability', '"better_supabase"."shift_availability"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tax_codes', '"better_supabase"."tax_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tax_rates', '"better_supabase"."tax_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_tax_lines', '"better_supabase"."invoice_tax_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tax_returns', '"better_supabase"."tax_returns"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.eu_sales_list_lines', '"better_supabase"."eu_sales_list_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tax_vat_filings', '"better_supabase"."tax_vat_filings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_recognition_schedules', '"better_supabase"."accounting_recognition_schedules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_recognition_rows', '"better_supabase"."accounting_recognition_rows"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_settings', '"better_supabase"."accounting_settings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_accounts', '"better_supabase"."accounting_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_account_roles', '"better_supabase"."accounting_account_roles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_posting_setup', '"better_supabase"."accounting_posting_setup"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_posting_gaps', '"better_supabase"."accounting_posting_gaps"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_rgs_mappings', '"better_supabase"."accounting_rgs_mappings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_import_reports', '"better_supabase"."accounting_import_reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_journals', '"better_supabase"."accounting_journals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_periods', '"better_supabase"."accounting_periods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_entries', '"better_supabase"."accounting_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_entry_lines', '"better_supabase"."accounting_entry_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimensions', '"better_supabase"."accounting_dimensions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimension_values', '"better_supabase"."accounting_dimension_values"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimension_defaults', '"better_supabase"."accounting_dimension_defaults"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimension_rules', '"better_supabase"."accounting_dimension_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimension_blocks', '"better_supabase"."accounting_dimension_blocks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_allocation_rules', '"better_supabase"."accounting_allocation_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_allocation_targets', '"better_supabase"."accounting_allocation_targets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_allocation_runs', '"better_supabase"."accounting_allocation_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_consolidation_settings', '"better_supabase"."accounting_consolidation_settings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_entities', '"better_supabase"."accounting_entities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_interentity_accounts', '"better_supabase"."accounting_interentity_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_interentity_links', '"better_supabase"."accounting_interentity_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_consolidation_rates', '"better_supabase"."accounting_consolidation_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_consolidation_groups', '"better_supabase"."accounting_consolidation_groups"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_consolidation_members', '"better_supabase"."accounting_consolidation_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_fx_rates', '"better_supabase"."accounting_fx_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_opening_balances', '"better_supabase"."accounting_opening_balances"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_budgets', '"better_supabase"."accounting_budgets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_budget_lines', '"better_supabase"."accounting_budget_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.acknowledgement_assignments', '"better_supabase"."acknowledgement_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.acknowledgements', '"better_supabase"."acknowledgements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.acknowledgement_notices', '"better_supabase"."acknowledgement_notices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.consent_purposes', '"better_supabase"."consent_purposes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.consents', '"better_supabase"."consents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.consent_signals', '"better_supabase"."consent_signals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.consent_receipts', '"better_supabase"."consent_receipts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.observation_definitions', '"better_supabase"."observation_definitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.observations', '"better_supabase"."observations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.medications', '"better_supabase"."medications"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.medication_orders', '"better_supabase"."medication_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.medication_administrations', '"better_supabase"."medication_administrations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plans', '"better_supabase"."care_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plan_problems', '"better_supabase"."care_plan_problems"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plan_goals', '"better_supabase"."care_plan_goals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plan_actions', '"better_supabase"."care_plan_actions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plan_evaluations', '"better_supabase"."care_plan_evaluations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inspection_programs', '"better_supabase"."inspection_programs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inspections', '"better_supabase"."inspections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inspection_members', '"better_supabase"."inspection_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inspection_findings', '"better_supabase"."inspection_findings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.boms', '"better_supabase"."boms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_centers', '"better_supabase"."work_centers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bom_operations', '"better_supabase"."bom_operations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bom_components', '"better_supabase"."bom_components"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.production_orders', '"better_supabase"."production_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.production_order_operations', '"better_supabase"."production_order_operations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.production_consumptions', '"better_supabase"."production_consumptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_lot_links', '"better_supabase"."stock_lot_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_accounts', '"better_supabase"."bank_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_rules', '"better_supabase"."bank_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_statements', '"better_supabase"."bank_statements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_transactions', '"better_supabase"."bank_transactions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_matches', '"better_supabase"."bank_matches"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_connections', '"better_supabase"."bank_connections"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.payment_batches', '"better_supabase"."payment_batches"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_batch_items', '"better_supabase"."payment_batch_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meetings', '"better_supabase"."meetings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meeting_attendees', '"better_supabase"."meeting_attendees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meeting_agenda_items', '"better_supabase"."meeting_agenda_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meeting_decisions', '"better_supabase"."meeting_decisions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meeting_action_items', '"better_supabase"."meeting_action_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.legal_entities', '"better_supabase"."legal_entities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.legal_entity_settings', '"better_supabase"."legal_entity_settings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_products', '"better_supabase"."funding_products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_awards', '"better_supabase"."funding_awards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_deliveries', '"better_supabase"."funding_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_claims', '"better_supabase"."funding_claims"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_claim_lines', '"better_supabase"."funding_claim_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payroll_runs', '"better_supabase"."payroll_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payroll_lines', '"better_supabase"."payroll_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_plans', '"better_supabase"."maintenance_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_plan_parts', '"better_supabase"."maintenance_plan_parts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_meters', '"better_supabase"."maintenance_meters"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_meter_readings', '"better_supabase"."maintenance_meter_readings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_calibrations', '"better_supabase"."maintenance_calibrations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.warranty_claims', '"better_supabase"."warranty_claims"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.warranty_claim_lines', '"better_supabase"."warranty_claim_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.warranty_claim_feedback', '"better_supabase"."warranty_claim_feedback"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.warranty_claim_credits', '"better_supabase"."warranty_claim_credits"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dam_usage_rights', '"better_supabase"."dam_usage_rights"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dam_renditions', '"better_supabase"."dam_renditions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_templates', '"better_supabase"."document_templates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_text_blocks', '"better_supabase"."document_text_blocks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rendered_documents', '"better_supabase"."rendered_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lims_methods', '"better_supabase"."lims_methods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lims_samples', '"better_supabase"."lims_samples"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lims_results', '"better_supabase"."lims_results"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_cycles', '"better_supabase"."appraisal_cycles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisals', '"better_supabase"."appraisals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_reviews', '"better_supabase"."appraisal_reviews"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_calibrations', '"better_supabase"."appraisal_calibrations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_competencies', '"better_supabase"."appraisal_competencies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_review_ratings', '"better_supabase"."appraisal_review_ratings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_goals', '"better_supabase"."appraisal_goals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pick_waves', '"better_supabase"."pick_waves"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pick_lists', '"better_supabase"."pick_lists"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pick_lines', '"better_supabase"."pick_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.count_plans', '"better_supabase"."count_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.putaway_rules', '"better_supabase"."putaway_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bin_slots', '"better_supabase"."bin_slots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tyre_sets', '"better_supabase"."tyre_sets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.variant_sizes', '"better_supabase"."variant_sizes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfqs', '"better_supabase"."rfqs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfq_lines', '"better_supabase"."rfq_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfq_suppliers', '"better_supabase"."rfq_suppliers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfq_quotes', '"better_supabase"."rfq_quotes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfq_quote_lines', '"better_supabase"."rfq_quote_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tills', '"better_supabase"."tills"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.till_sessions', '"better_supabase"."till_sessions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.till_movements', '"better_supabase"."till_movements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.till_counts', '"better_supabase"."till_counts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.till_deposits', '"better_supabase"."till_deposits"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_rules', '"better_supabase"."care_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_alerts', '"better_supabase"."care_alerts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.periods', '"better_supabase"."periods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deadlines', '"better_supabase"."deadlines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_plans', '"better_supabase"."commission_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_plan_versions', '"better_supabase"."commission_plan_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_payout_plans', '"better_supabase"."commission_payout_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_payout_assignments', '"better_supabase"."commission_payout_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_clawbacks', '"better_supabase"."commission_clawbacks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_assignments', '"better_supabase"."commission_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commissions', '"better_supabase"."commissions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_statements', '"better_supabase"."commission_statements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.referral_codes', '"better_supabase"."referral_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.referrals', '"better_supabase"."referrals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.prescriptions', '"better_supabase"."prescriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.checkout_sessions', '"better_supabase"."checkout_sessions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.agent_mandates', '"better_supabase"."agent_mandates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisory_products', '"better_supabase"."advisory_products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisory_product_versions', '"better_supabase"."advisory_product_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sbom_components', '"better_supabase"."sbom_components"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.vulnerabilities', '"better_supabase"."vulnerabilities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.vex_statements', '"better_supabase"."vex_statements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisories', '"better_supabase"."advisories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisory_vulnerabilities', '"better_supabase"."advisory_vulnerabilities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisory_revisions', '"better_supabase"."advisory_revisions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.prompt_versions', '"better_supabase"."prompt_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.prompt_labels', '"better_supabase"."prompt_labels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.eval_datasets', '"better_supabase"."eval_datasets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.eval_runs', '"better_supabase"."eval_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.eval_calibrations', '"better_supabase"."eval_calibrations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.eval_monitors', '"better_supabase"."eval_monitors"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.guardrail_policies', '"better_supabase"."guardrail_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.guardrail_decisions', '"better_supabase"."guardrail_decisions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.option_sets', '"better_supabase"."option_sets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.option_set_items', '"better_supabase"."option_set_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.record_shares', '"better_supabase"."record_shares"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rental_rates', '"better_supabase"."rental_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rentals', '"better_supabase"."rentals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rental_lines', '"better_supabase"."rental_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.financing_agreements', '"better_supabase"."financing_agreements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.financing_installments', '"better_supabase"."financing_installments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_plans', '"better_supabase"."subscription_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_plan_prices', '"better_supabase"."subscription_plan_prices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscriptions', '"better_supabase"."subscriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_lines', '"better_supabase"."subscription_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_periods', '"better_supabase"."subscription_periods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_events', '"better_supabase"."subscription_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_changes', '"better_supabase"."subscription_changes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.value_wallets', '"better_supabase"."value_wallets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.value_lots', '"better_supabase"."value_lots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.value_movements', '"better_supabase"."value_movements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lifecycle_documents', '"better_supabase"."lifecycle_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_accounts', '"better_supabase"."payment_accounts"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.payments', '"better_supabase"."payments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_refunds', '"better_supabase"."payment_refunds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_disputes', '"better_supabase"."payment_disputes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_methods', '"better_supabase"."payment_methods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_mandates', '"better_supabase"."payment_mandates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_links', '"better_supabase"."document_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_closures', '"better_supabase"."document_closures"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.letterheads', '"better_supabase"."letterheads"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.print_formats', '"better_supabase"."print_formats"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.printed_documents', '"better_supabase"."printed_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reports', '"better_supabase"."reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.report_dashboards', '"better_supabase"."report_dashboards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.report_panels', '"better_supabase"."report_panels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.report_exports', '"better_supabase"."report_exports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sync_connections', '"better_supabase"."sync_connections"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.sync_id_maps', '"better_supabase"."sync_id_maps"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sync_states', '"better_supabase"."sync_states"', 'tenant_id', true, array['claim']::text[], true),
    ('organization', 'better_supabase.sync_connection_cursors', '"better_supabase"."sync_connection_cursors"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sync_connection_webhook_keys', '"better_supabase"."sync_connection_webhook_keys"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.campaigns', '"better_supabase"."campaigns"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.campaign_recipients', '"better_supabase"."campaign_recipients"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.campaign_suppressions', '"better_supabase"."campaign_suppressions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.campaign_conversions', '"better_supabase"."campaign_conversions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calls', '"better_supabase"."calls"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.phone_numbers', '"better_supabase"."phone_numbers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.row_scopes', '"better_supabase"."row_scopes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.holiday_calendars', '"better_supabase"."holiday_calendars"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.public_holidays', '"better_supabase"."public_holidays"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.attendance_records', '"better_supabase"."attendance_records"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sick_leave_cases', '"better_supabase"."sick_leave_cases"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sick_leave_updates', '"better_supabase"."sick_leave_updates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rule_profiles', '"better_supabase"."time_rule_profiles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rules', '"better_supabase"."time_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rule_runs', '"better_supabase"."time_rule_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rule_lines', '"better_supabase"."time_rule_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_budgets', '"better_supabase"."project_budgets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_billing_methods', '"better_supabase"."project_billing_methods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_phase_fees', '"better_supabase"."project_phase_fees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_change_orders', '"better_supabase"."project_change_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_budget_lines', '"better_supabase"."project_budget_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.duplicate_candidates', '"better_supabase"."duplicate_candidates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.duplicate_merges', '"better_supabase"."duplicate_merges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.connections', '"better_supabase"."connections"', 'tenant_id', true, array['refresh_claim', 'credential_ref']::text[], true),
    ('organization', 'better_supabase.connection_syncs', '"better_supabase"."connection_syncs"', 'tenant_id', true, array['claim']::text[], true),
    ('organization', 'better_supabase.connection_mappings', '"better_supabase"."connection_mappings"', 'tenant_id', true, '{}'::text[], true)
  ) as t(subject, name, tbl, col, purge, omit, exported)
  ) as t(subject, name, tbl, col, purge, omit, exported)
$function$;

CREATE OR REPLACE FUNCTION better_supabase.link (
  tenant      uuid,
  kind        text,
  source_type text,
  source_id   text,
  target_type text,
  target_id   text,
  data        jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_kind text;
  v_inverted boolean;
  v_acyclic boolean;
  v_single boolean;
  v_symmetric boolean;
  v_source_type text;
  v_source_id text;
  v_target_type text;
  v_target_id text;
  v_service constant boolean := coalesce(auth.role() = 'service_role', false);
  v_id uuid;
  v_created boolean := false;
  v_previous jsonb;
  v_replaced jsonb;
  v_old "better_supabase"."relations";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'relations.manage'), false)) then
    raise exception 'not allowed to link records' using errcode = '42501', hint = 'RELATION_FORBIDDEN';
  end if;
  if link.data is not null and jsonb_typeof(link.data) <> 'object' then
    raise exception 'data must be an object' using errcode = '22023', hint = 'RELATION_INVALID';
  end if;
  if link.source_type = link.target_type and link.source_id = link.target_id then
    raise exception 'a record can''t link to itself' using errcode = '22023', hint = 'RELATION_SELF';
  end if;

  select k.canonical, k.inverted, k.acyclic, k.single, k.both_ways
    into v_kind, v_inverted, v_acyclic, v_single, v_symmetric
    from (values ('blocks', 'blocks', false, true, false, false, 'blocked_by'), ('blocked_by', 'blocks', true, true, false, false, 'blocks'), ('parent', 'parent', false, true, true, false, 'children'), ('children', 'parent', true, true, true, false, 'parent'), ('relates', 'relates', false, false, false, true, 'relates'), ('created_from', 'created_from', false, true, true, false, 'converted_to'), ('converted_to', 'created_from', true, true, true, false, 'created_from'), ('variant_of', 'variant_of', false, true, true, false, 'variants'), ('variants', 'variant_of', true, true, true, false, 'variant_of'), ('represents', 'represents', false, false, false, false, 'represented_by'), ('represented_by', 'represents', true, false, false, false, 'represents'), ('mitigated_by', 'mitigated_by', false, false, false, false, 'mitigates'), ('mitigates', 'mitigated_by', true, false, false, false, 'mitigated_by'), ('materialized_as', 'materialized_as', false, false, false, false, 'materializes'), ('materializes', 'materialized_as', true, false, false, false, 'materialized_as'), ('affects', 'affects', false, false, false, false, 'affected_by'), ('affected_by', 'affects', true, false, false, false, 'affects'), ('assesses', 'assesses', false, false, false, false, 'assessed_by'), ('assessed_by', 'assesses', true, false, false, false, 'assesses'), ('reported_as', 'reported_as', false, false, false, false, 'reports'), ('reports', 'reported_as', true, false, false, false, 'reported_as'), ('tracked_as', 'tracked_as', false, false, false, false, 'tracks'), ('tracks', 'tracked_as', true, false, false, false, 'tracked_as')) as k(name, canonical, inverted, acyclic, single, both_ways, opposite) where k.name = link.kind;
  if v_kind is null then
    raise exception 'unknown relation kind' using errcode = '22023', hint = 'RELATION_KIND_UNKNOWN';
  end if;
  if v_inverted then
    v_source_type := link.target_type; v_source_id := link.target_id;
    v_target_type := link.source_type; v_target_id := link.source_id;
  else
    v_source_type := link.source_type; v_source_id := link.source_id;
    v_target_type := link.target_type; v_target_id := link.target_id;
  end if;
  if v_symmetric and (v_source_type, v_source_id) > (v_target_type, v_target_id) then
    select v_target_type, v_target_id, v_source_type, v_source_id
      into v_source_type, v_source_id, v_target_type, v_target_id;
  end if;
  if v_kind = 'variant_of' and not (v_source_type in ('drive_node') and v_target_type in ('drive_node')) then
    raise exception 'this kind of link doesn''t accept these record types' using errcode = '22023', hint = 'RELATION_TYPE_NOT_ALLOWED';
  end if;
  if v_kind = 'represents' and not (v_source_type in ('person') and v_target_type in ('customer', 'drive_node')) then
    raise exception 'this kind of link doesn''t accept these record types' using errcode = '22023', hint = 'RELATION_TYPE_NOT_ALLOWED';
  end if;
  if v_kind = 'mitigated_by' and not (v_source_type in ('risk') and v_target_type in ('control', 'work_item', 'drive_node')) then
    raise exception 'this kind of link doesn''t accept these record types' using errcode = '22023', hint = 'RELATION_TYPE_NOT_ALLOWED';
  end if;
  if v_kind = 'materialized_as' and not (v_source_type in ('risk') and v_target_type in ('case')) then
    raise exception 'this kind of link doesn''t accept these record types' using errcode = '22023', hint = 'RELATION_TYPE_NOT_ALLOWED';
  end if;
  if v_kind = 'affects' and not (v_source_type in ('case')) then
    raise exception 'this kind of link doesn''t accept these record types' using errcode = '22023', hint = 'RELATION_TYPE_NOT_ALLOWED';
  end if;
  if v_kind = 'assesses' and not (v_source_type in ('inspection') and v_target_type in ('control')) then
    raise exception 'this kind of link doesn''t accept these record types' using errcode = '22023', hint = 'RELATION_TYPE_NOT_ALLOWED';
  end if;
  if v_kind = 'reported_as' and not (v_source_type in ('vulnerability') and v_target_type in ('incident')) then
    raise exception 'this kind of link doesn''t accept these record types' using errcode = '22023', hint = 'RELATION_TYPE_NOT_ALLOWED';
  end if;
  if v_kind = 'tracked_as' and not (v_source_type in ('vulnerability', 'advisory') and v_target_type in ('risk')) then
    raise exception 'this kind of link doesn''t accept these record types' using errcode = '22023', hint = 'RELATION_TYPE_NOT_ALLOWED';
  end if;
  if not (case link.source_type
    when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'messages.read'), false))
    when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'messages.read'), false))
    when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'messages.read'), false))
    when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'contacts.read'), false))
    when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'contacts.read'), false))
    when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'deals.read'), false))
    when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'courses.read'), false))
    when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'posts.read'), false))
    when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'activities.read'), false))
    when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'quotes.read'), false))
    when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'tasks.read'), false))
    when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'tasks.read'), false))
    when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'employees.read'), false))
    when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'ledger.read'), false))
    when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'invoices.read'), false))
    when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'catalog.read'), false))
    when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'catalog.read'), false))
    when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'rfqs.read'), false))
    when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'tills.read'), false))
    when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'orders.read'), false))
    when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'calendar.read'), false))
    when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'bookings.read'), false))
    when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'assets.read'), false))
    when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'assets.read'), false))
    when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'leases.read'), false))
    when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'rentals.read'), false))
    when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'financing.read'), false))
    when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'subscriptions.read'), false))
    when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'stored_value.read'), false))
    when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'expenses.read'), false))
    when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'expenses.read'), false))
    when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'donations.read'), false))
    when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'warranty.read'), false))
    when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'dispatch.read'), false))
    when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'shipments.read'), false))
    when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'contracts.read'), false))
    when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'compliance.read'), false))
    when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'compliance.read'), false))
    when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'qualifications.read'), false))
    when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'risks.read'), false))
    when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'cases.read'), false))
    when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'inspections.read'), false))
    when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'inspections.read'), false))
    when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'inspections.read'), false))
    when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'forms.read'), false))
    when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'meetings.read'), false))
    when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'meetings.read'), false))
    when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'maintenance.read'), false))
    when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'dam.read'), false))
    when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'lims.read'), false))
    when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'tax.read'), false))
    when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'manufacturing.read'), false))
    when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'manufacturing.read'), false))
    when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'banking.read'), false))
    when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'care_plans.read'), false))
    when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'incidents.read'), false))
    when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'advisories.read'), false))
    when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'advisories.read'), false))
    when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'advisories.read'), false))
    when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'content.read'), false))
    when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'documents.read'), false))
    when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (link.source_id)::uuid and s."organization_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'customers.read'), false))
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant and (v_service or (coalesce(better_supabase.can('tenant', link.tenant, 'drive.read'), false) and coalesce("better_supabase"."drive_node_readable"(s."id"), false))))
    when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (link.source_id)::uuid and s."id" = link.tenant)
    when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (link.source_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'hiring.read'), false))
    when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (link.source_id)::uuid and s."organization_id" = link.tenant)
    when 'project' then exists (select 1 from "public"."projects" s where s."id" = (link.source_id)::uuid and s."organization_id" = link.tenant)
    when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (link.source_id)::uuid and s."organization_id" = link.tenant)
    else false
  end)
     or not (case link.target_type
    when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'messages.read'), false))
    when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'messages.read'), false))
    when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'messages.read'), false))
    when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'contacts.read'), false))
    when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'contacts.read'), false))
    when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'deals.read'), false))
    when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'courses.read'), false))
    when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'posts.read'), false))
    when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'activities.read'), false))
    when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'quotes.read'), false))
    when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'tasks.read'), false))
    when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'tasks.read'), false))
    when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'employees.read'), false))
    when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'ledger.read'), false))
    when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'invoices.read'), false))
    when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'catalog.read'), false))
    when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'catalog.read'), false))
    when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'rfqs.read'), false))
    when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'tills.read'), false))
    when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'orders.read'), false))
    when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'calendar.read'), false))
    when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'bookings.read'), false))
    when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'assets.read'), false))
    when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'assets.read'), false))
    when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'leases.read'), false))
    when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'rentals.read'), false))
    when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'financing.read'), false))
    when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'subscriptions.read'), false))
    when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'stored_value.read'), false))
    when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'expenses.read'), false))
    when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'expenses.read'), false))
    when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'donations.read'), false))
    when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'warranty.read'), false))
    when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'dispatch.read'), false))
    when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'shipments.read'), false))
    when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'contracts.read'), false))
    when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'compliance.read'), false))
    when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'compliance.read'), false))
    when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'qualifications.read'), false))
    when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'risks.read'), false))
    when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'cases.read'), false))
    when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'inspections.read'), false))
    when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'inspections.read'), false))
    when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'inspections.read'), false))
    when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'forms.read'), false))
    when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'meetings.read'), false))
    when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'meetings.read'), false))
    when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'maintenance.read'), false))
    when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'dam.read'), false))
    when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'lims.read'), false))
    when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'tax.read'), false))
    when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'manufacturing.read'), false))
    when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'manufacturing.read'), false))
    when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'banking.read'), false))
    when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'care_plans.read'), false))
    when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'incidents.read'), false))
    when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'advisories.read'), false))
    when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'advisories.read'), false))
    when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'advisories.read'), false))
    when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'content.read'), false))
    when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'documents.read'), false))
    when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (link.target_id)::uuid and s."organization_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'customers.read'), false))
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant and (v_service or (coalesce(better_supabase.can('tenant', link.tenant, 'drive.read'), false) and coalesce("better_supabase"."drive_node_readable"(s."id"), false))))
    when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (link.target_id)::uuid and s."id" = link.tenant)
    when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (link.target_id)::uuid and s."tenant_id" = link.tenant) and (v_service or coalesce(better_supabase.can('tenant', link.tenant, 'hiring.read'), false))
    when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (link.target_id)::uuid and s."organization_id" = link.tenant)
    when 'project' then exists (select 1 from "public"."projects" s where s."id" = (link.target_id)::uuid and s."organization_id" = link.tenant)
    when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (link.target_id)::uuid and s."organization_id" = link.tenant)
    else false
  end) then
    raise exception 'not allowed to link these records' using errcode = '42501', hint = 'RELATION_SUBJECT_FORBIDDEN';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_relation_link"(uuid, text, text, text, text, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::text, $4::text, $5::text, $6::text)', v_hook::oid::regproc)
        using link.tenant, v_kind, v_source_type, v_source_id, v_target_type, v_target_id;
    end if;
  end;
  if v_acyclic or v_single then
    perform pg_advisory_xact_lock(hashtext(link.tenant::text || ':relation:' || v_kind));
  end if;
  select "id", "data" into v_id, v_previous from "better_supabase"."relations"
    where "tenant_id" = link.tenant and "kind" = v_kind
      and "source_type" = v_source_type and "source_id" = v_source_id
      and "target_type" = v_target_type and "target_id" = v_target_id;
  if v_id is null then
    if v_kind = 'represents' and not coalesce((jsonb_typeof(coalesce(link.data, '{}'::jsonb)) = 'object'
      and (coalesce(link.data, '{}'::jsonb) ->> 'role') in ('legal_representative', 'guardian', 'mentor', 'curator', 'parent', 'contact_person', 'emergency_contact', 'other')
      and (coalesce(link.data, '{}'::jsonb) ->> 'authority') in ('inform', 'act')
      and (coalesce(link.data, '{}'::jsonb) -> 'valid_from' is null or (jsonb_typeof(coalesce(link.data, '{}'::jsonb) -> 'valid_from') = 'string' and pg_input_is_valid(coalesce(link.data, '{}'::jsonb) ->> 'valid_from', 'date')))
      and (coalesce(link.data, '{}'::jsonb) -> 'valid_until' is null or (jsonb_typeof(coalesce(link.data, '{}'::jsonb) -> 'valid_until') = 'string' and pg_input_is_valid(coalesce(link.data, '{}'::jsonb) ->> 'valid_until', 'date')))
      and case when pg_input_is_valid(coalesce(link.data, '{}'::jsonb) ->> 'valid_from', 'date') and pg_input_is_valid(coalesce(link.data, '{}'::jsonb) ->> 'valid_until', 'date')
        then (coalesce(link.data, '{}'::jsonb) ->> 'valid_from')::date <= (coalesce(link.data, '{}'::jsonb) ->> 'valid_until')::date else true end), false) then
      raise exception 'this kind of link doesn''t accept this data' using errcode = '22023', hint = 'RELATION_DATA_INVALID';
    end if;
    if v_acyclic and exists (
      with recursive reach(t, i, depth) as (
        select v_target_type, v_target_id, 0
        union
        select r."target_type", r."target_id", reach.depth + 1
        from "better_supabase"."relations" r join reach
          on r."source_type" = reach.t and r."source_id" = reach.i
        where r."tenant_id" = link.tenant and r."kind" = v_kind and reach.depth < 1000
      )
      select 1 from reach where t = v_source_type and i = v_source_id
    ) then
      raise exception 'this link would create a cycle' using errcode = '23514', hint = 'RELATION_CYCLE';
    end if;
    if v_single then
      delete from "better_supabase"."relations"
        where "tenant_id" = link.tenant and "kind" = v_kind
          and "source_type" = v_source_type and "source_id" = v_source_id
        returning * into v_old;
      if v_old."id" is not null then
        v_replaced := jsonb_build_object('targetType', v_old."target_type", 'targetId', v_old."target_id", 'data', v_old."data");
        perform "better_supabase".emit_event('subject.unlinked', jsonb_build_object('organizationId', link.tenant, 'id', v_old."id", 'kind', v_kind, 'subjectType', v_source_type, 'subjectId', v_source_id, 'targetType', v_old."target_type", 'targetId', v_old."target_id"), 'subjects/' || v_source_type || '/' || v_source_id, (link.tenant)::text, null, 'better-supabase/relations');
      end if;
    end if;
    insert into "better_supabase"."relations" ("tenant_id", "kind", "source_type", "source_id", "target_type", "target_id", "data", "created_by")
    values (link.tenant, v_kind, v_source_type, v_source_id, v_target_type, v_target_id, coalesce(link.data, '{}'::jsonb), auth.uid())
    returning "id" into v_id;
    v_created := true;
    perform "better_supabase".emit_event('subject.linked', jsonb_build_object('organizationId', link.tenant, 'id', v_id, 'kind', v_kind, 'subjectType', v_source_type, 'subjectId', v_source_id, 'targetType', v_target_type, 'targetId', v_target_id), 'subjects/' || v_source_type || '/' || v_source_id, (link.tenant)::text, null, 'better-supabase/relations');
  elsif link.data is not null then
    if v_kind = 'represents' and not coalesce((jsonb_typeof(link.data) = 'object'
      and (link.data ->> 'role') in ('legal_representative', 'guardian', 'mentor', 'curator', 'parent', 'contact_person', 'emergency_contact', 'other')
      and (link.data ->> 'authority') in ('inform', 'act')
      and (link.data -> 'valid_from' is null or (jsonb_typeof(link.data -> 'valid_from') = 'string' and pg_input_is_valid(link.data ->> 'valid_from', 'date')))
      and (link.data -> 'valid_until' is null or (jsonb_typeof(link.data -> 'valid_until') = 'string' and pg_input_is_valid(link.data ->> 'valid_until', 'date')))
      and case when pg_input_is_valid(link.data ->> 'valid_from', 'date') and pg_input_is_valid(link.data ->> 'valid_until', 'date')
        then (link.data ->> 'valid_from')::date <= (link.data ->> 'valid_until')::date else true end), false) then
      raise exception 'this kind of link doesn''t accept this data' using errcode = '22023', hint = 'RELATION_DATA_INVALID';
    end if;
    update "better_supabase"."relations" set "data" = link.data where "id" = v_id;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_relation_link"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_id;
    end if;
  end;
  return jsonb_build_object(
    'id', v_id, 'kind', v_kind, 'created', v_created,
    'sourceType', v_source_type, 'sourceId', v_source_id,
    'targetType', v_target_type, 'targetId', v_target_id,
    'previousData', case when v_created then null else v_previous end,
    'replaced', v_replaced);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.unlink (
  tenant      uuid,
  kind        text,
  source_type text,
  source_id   text,
  target_type text,
  target_id   text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_kind text;
  v_inverted boolean;
  v_acyclic boolean;
  v_single boolean;
  v_symmetric boolean;
  v_source_type text;
  v_source_id text;
  v_target_type text;
  v_target_id text;
  v_service constant boolean := coalesce(auth.role() = 'service_role', false);
  v_old "better_supabase"."relations";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'relations.manage'), false)) then
    raise exception 'not allowed to unlink records' using errcode = '42501', hint = 'RELATION_FORBIDDEN';
  end if;

  select k.canonical, k.inverted, k.acyclic, k.single, k.both_ways
    into v_kind, v_inverted, v_acyclic, v_single, v_symmetric
    from (values ('blocks', 'blocks', false, true, false, false, 'blocked_by'), ('blocked_by', 'blocks', true, true, false, false, 'blocks'), ('parent', 'parent', false, true, true, false, 'children'), ('children', 'parent', true, true, true, false, 'parent'), ('relates', 'relates', false, false, false, true, 'relates'), ('created_from', 'created_from', false, true, true, false, 'converted_to'), ('converted_to', 'created_from', true, true, true, false, 'created_from'), ('variant_of', 'variant_of', false, true, true, false, 'variants'), ('variants', 'variant_of', true, true, true, false, 'variant_of'), ('represents', 'represents', false, false, false, false, 'represented_by'), ('represented_by', 'represents', true, false, false, false, 'represents'), ('mitigated_by', 'mitigated_by', false, false, false, false, 'mitigates'), ('mitigates', 'mitigated_by', true, false, false, false, 'mitigated_by'), ('materialized_as', 'materialized_as', false, false, false, false, 'materializes'), ('materializes', 'materialized_as', true, false, false, false, 'materialized_as'), ('affects', 'affects', false, false, false, false, 'affected_by'), ('affected_by', 'affects', true, false, false, false, 'affects'), ('assesses', 'assesses', false, false, false, false, 'assessed_by'), ('assessed_by', 'assesses', true, false, false, false, 'assesses'), ('reported_as', 'reported_as', false, false, false, false, 'reports'), ('reports', 'reported_as', true, false, false, false, 'reported_as'), ('tracked_as', 'tracked_as', false, false, false, false, 'tracks'), ('tracks', 'tracked_as', true, false, false, false, 'tracked_as')) as k(name, canonical, inverted, acyclic, single, both_ways, opposite) where k.name = unlink.kind;
  if v_kind is null then
    raise exception 'unknown relation kind' using errcode = '22023', hint = 'RELATION_KIND_UNKNOWN';
  end if;
  if v_inverted then
    v_source_type := unlink.target_type; v_source_id := unlink.target_id;
    v_target_type := unlink.source_type; v_target_id := unlink.source_id;
  else
    v_source_type := unlink.source_type; v_source_id := unlink.source_id;
    v_target_type := unlink.target_type; v_target_id := unlink.target_id;
  end if;
  if v_symmetric and (v_source_type, v_source_id) > (v_target_type, v_target_id) then
    select v_target_type, v_target_id, v_source_type, v_source_id
      into v_source_type, v_source_id, v_target_type, v_target_id;
  end if;
  if not (case unlink.source_type
    when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'messages.read'), false))
    when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'messages.read'), false))
    when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'messages.read'), false))
    when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'contacts.read'), false))
    when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'contacts.read'), false))
    when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'deals.read'), false))
    when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'courses.read'), false))
    when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'posts.read'), false))
    when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'activities.read'), false))
    when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'quotes.read'), false))
    when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'tasks.read'), false))
    when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'tasks.read'), false))
    when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'employees.read'), false))
    when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'ledger.read'), false))
    when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'invoices.read'), false))
    when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'catalog.read'), false))
    when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'catalog.read'), false))
    when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'rfqs.read'), false))
    when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'tills.read'), false))
    when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'orders.read'), false))
    when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'calendar.read'), false))
    when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'bookings.read'), false))
    when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'assets.read'), false))
    when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'assets.read'), false))
    when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'leases.read'), false))
    when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'rentals.read'), false))
    when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'financing.read'), false))
    when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'subscriptions.read'), false))
    when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'stored_value.read'), false))
    when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'expenses.read'), false))
    when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'expenses.read'), false))
    when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'donations.read'), false))
    when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'warranty.read'), false))
    when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'dispatch.read'), false))
    when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'shipments.read'), false))
    when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'contracts.read'), false))
    when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'compliance.read'), false))
    when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'compliance.read'), false))
    when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'qualifications.read'), false))
    when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'risks.read'), false))
    when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'cases.read'), false))
    when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'inspections.read'), false))
    when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'inspections.read'), false))
    when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'inspections.read'), false))
    when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'forms.read'), false))
    when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'meetings.read'), false))
    when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'meetings.read'), false))
    when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'maintenance.read'), false))
    when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'dam.read'), false))
    when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'lims.read'), false))
    when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'tax.read'), false))
    when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'manufacturing.read'), false))
    when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'manufacturing.read'), false))
    when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'banking.read'), false))
    when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'care_plans.read'), false))
    when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'incidents.read'), false))
    when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'advisories.read'), false))
    when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'advisories.read'), false))
    when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'advisories.read'), false))
    when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'content.read'), false))
    when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'documents.read'), false))
    when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (unlink.source_id)::uuid and s."organization_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'customers.read'), false))
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant and (v_service or (coalesce(better_supabase.can('tenant', unlink.tenant, 'drive.read'), false) and coalesce("better_supabase"."drive_node_readable"(s."id"), false))))
    when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (unlink.source_id)::uuid and s."id" = unlink.tenant)
    when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (unlink.source_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'hiring.read'), false))
    when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (unlink.source_id)::uuid and s."organization_id" = unlink.tenant)
    when 'project' then exists (select 1 from "public"."projects" s where s."id" = (unlink.source_id)::uuid and s."organization_id" = unlink.tenant)
    when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (unlink.source_id)::uuid and s."organization_id" = unlink.tenant)
    else false
  end)
     or not (case unlink.target_type
    when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'messages.read'), false))
    when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'messages.read'), false))
    when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'messages.read'), false))
    when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'contacts.read'), false))
    when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'contacts.read'), false))
    when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'deals.read'), false))
    when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'courses.read'), false))
    when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'posts.read'), false))
    when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'activities.read'), false))
    when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'quotes.read'), false))
    when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'tasks.read'), false))
    when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'tasks.read'), false))
    when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'employees.read'), false))
    when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'ledger.read'), false))
    when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'invoices.read'), false))
    when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'catalog.read'), false))
    when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'catalog.read'), false))
    when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'rfqs.read'), false))
    when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'tills.read'), false))
    when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'orders.read'), false))
    when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'calendar.read'), false))
    when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'bookings.read'), false))
    when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'assets.read'), false))
    when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'assets.read'), false))
    when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'leases.read'), false))
    when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'rentals.read'), false))
    when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'financing.read'), false))
    when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'subscriptions.read'), false))
    when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'stored_value.read'), false))
    when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'expenses.read'), false))
    when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'expenses.read'), false))
    when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'donations.read'), false))
    when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'warranty.read'), false))
    when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'dispatch.read'), false))
    when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'shipments.read'), false))
    when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'contracts.read'), false))
    when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'compliance.read'), false))
    when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'compliance.read'), false))
    when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'qualifications.read'), false))
    when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'risks.read'), false))
    when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'cases.read'), false))
    when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'inspections.read'), false))
    when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'inspections.read'), false))
    when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'inspections.read'), false))
    when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'forms.read'), false))
    when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'meetings.read'), false))
    when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'meetings.read'), false))
    when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'maintenance.read'), false))
    when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'dam.read'), false))
    when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'lims.read'), false))
    when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'tax.read'), false))
    when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'manufacturing.read'), false))
    when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'manufacturing.read'), false))
    when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'banking.read'), false))
    when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'care_plans.read'), false))
    when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'incidents.read'), false))
    when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'advisories.read'), false))
    when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'advisories.read'), false))
    when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'advisories.read'), false))
    when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'content.read'), false))
    when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'documents.read'), false))
    when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (unlink.target_id)::uuid and s."organization_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'customers.read'), false))
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant and (v_service or (coalesce(better_supabase.can('tenant', unlink.tenant, 'drive.read'), false) and coalesce("better_supabase"."drive_node_readable"(s."id"), false))))
    when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (unlink.target_id)::uuid and s."id" = unlink.tenant)
    when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (unlink.target_id)::uuid and s."tenant_id" = unlink.tenant) and (v_service or coalesce(better_supabase.can('tenant', unlink.tenant, 'hiring.read'), false))
    when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (unlink.target_id)::uuid and s."organization_id" = unlink.tenant)
    when 'project' then exists (select 1 from "public"."projects" s where s."id" = (unlink.target_id)::uuid and s."organization_id" = unlink.tenant)
    when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (unlink.target_id)::uuid and s."organization_id" = unlink.tenant)
    else false
  end) then
    raise exception 'not allowed to unlink these records' using errcode = '42501', hint = 'RELATION_SUBJECT_FORBIDDEN';
  end if;
  delete from "better_supabase"."relations"
    where "tenant_id" = unlink.tenant and "kind" = v_kind
      and "source_type" = v_source_type and "source_id" = v_source_id
      and "target_type" = v_target_type and "target_id" = v_target_id
    returning * into v_old;
  if v_old."id" is null then
    return jsonb_build_object('removed', false, 'data', null);
  end if;
  perform "better_supabase".emit_event('subject.unlinked', jsonb_build_object('organizationId', unlink.tenant, 'id', v_old."id", 'kind', v_kind, 'subjectType', v_source_type, 'subjectId', v_source_id, 'targetType', v_target_type, 'targetId', v_target_id), 'subjects/' || v_source_type || '/' || v_source_id, (unlink.tenant)::text, null, 'better-supabase/relations');
  return jsonb_build_object('removed', true, 'data', v_old."data");
end;
$function$;
