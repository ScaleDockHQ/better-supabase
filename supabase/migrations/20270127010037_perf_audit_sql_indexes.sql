-- squawk-ignore-file ban-concurrent-index-creation-in-transaction
-- The Supabase CLI sends this file without a transaction block, so each
-- concurrent build runs on its own (.squawk.toml assumes one per file).
-- Built concurrently so writes keep going while each index builds, with a
-- lock_timeout so no build waits behind a long query.
set lock_timeout = '5s';

DROP INDEX CONCURRENTLY IF EXISTS "better_supabase"."retention_policies_tenant_idx";

CREATE INDEX CONCURRENTLY IF NOT EXISTS accounting_entry_lines_tenant_idx ON better_supabase.accounting_entry_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS accounting_recognition_rows_tenant_idx ON better_supabase.accounting_recognition_rows USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS ai_scheduled_tasks_tenant_idx ON better_supabase.ai_scheduled_tasks USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS approval_links_tenant_idx ON better_supabase.approval_links USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS billing_charge_rules_tenant_id_idx ON better_supabase.billing_charge_rules USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS bsb_rate_limit_rules_tenant_idx ON better_supabase.rate_limit_rules USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS bsb_rate_limits_window_idx ON better_supabase.rate_limits USING btree (window_started_at);

CREATE INDEX CONCURRENTLY IF NOT EXISTS carts_tenant_idx ON better_supabase.carts USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS connection_mappings_tenant_idx ON better_supabase.connection_mappings USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS contract_coverages_tenant_idx ON better_supabase.contract_coverages USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS data_exports_tenant_idx ON better_supabase.data_exports USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS data_subject_requests_tenant_idx ON better_supabase.data_subject_requests USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS enrollment_steps_tenant_idx ON better_supabase.enrollment_steps USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS flag_overrides_tenant_idx ON better_supabase.flag_overrides USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS goals_tenant_idx ON better_supabase.goals USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS import_chunks_open_idx ON better_supabase.import_chunks USING btree (run_id, entity)
  WHERE (status <> 'done'::text);

CREATE INDEX CONCURRENTLY IF NOT EXISTS import_records_export_hashes_idx ON better_supabase.import_records USING btree (tenant_id, source, ROLE, entity, scope, external_key);

CREATE INDEX CONCURRENTLY IF NOT EXISTS import_run_issues_tenant_idx ON better_supabase.import_run_issues USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS incident_regulatory_filings_tenant_id_idx ON better_supabase.incident_regulatory_filings USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS legal_holds_tenant_idx ON better_supabase.legal_holds USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS mail_messages_tenant_idx ON better_supabase.mail_messages USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS moderation_bans_tenant_idx ON better_supabase.moderation_bans USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS moderation_flaggers_tenant_idx ON better_supabase.moderation_flaggers USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS moderation_notices_tenant_idx ON better_supabase.moderation_notices USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS notification_digests_tenant_idx ON better_supabase.notification_digests USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS order_line_preparations_tenant_idx ON better_supabase.order_line_preparations USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS retention_policies_tenant_idx ON better_supabase.retention_policies USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS scores_tenant_idx ON better_supabase.scores USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS search_documents_browse_all_idx ON better_supabase.search_documents USING btree (tenant_id, sort_key, subject_id, subject_type);

CREATE INDEX CONCURRENTLY IF NOT EXISTS sla_policies_tenant_idx ON better_supabase.sla_policies USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS stock_lots_tenant_idx ON better_supabase.stock_lots USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS subject_lifecycles_tenant_idx ON better_supabase.subject_lifecycles USING btree (tenant_id);
