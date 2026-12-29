-- operation_permission is created again below with the same signature and grants,
-- in the same transaction, so no caller sees it missing.
-- squawk-ignore-file ban-drop-function
SET local check_function_bodies = off;

DROP FUNCTION "better_supabase"."operation_permission"(text);

CREATE OR REPLACE FUNCTION api.data_lifecycle_credentials()
  RETURNS TABLE (
    name     text,
    tbl      text,
    col      text,
    user_col text
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select * from "better_supabase"."data_lifecycle_credentials"() $function$;

CREATE OR REPLACE FUNCTION api.operation_permission (
  op text
)
  RETURNS text
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."operation_permission"($1) $function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_access_requests()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"access-requests","level":4,"operations":{"read":"access_requests.read","create":"access_requests.create","manage":"access_requests.manage","emergency":"access_requests.emergency","review":"access_requests.review"},"tables":[
  {"name":"better_supabase.access_requests","table":"\"better_supabase\".\"access_requests\"","user":"user_id","tenant":"tenant_id","restore":false,"record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_accounting()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"accounting","level":4,"operations":{"read":"accounting.read","write":"accounting.write","post":"accounting.post","close":"accounting.close","manage":"accounting.manage","consolidate":"accounting.consolidate"},"tables":[
  {"name":"better_supabase.accounting_recognition_schedules","table":"\"better_supabase\".\"accounting_recognition_schedules\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_recognition_rows","table":"\"better_supabase\".\"accounting_recognition_rows\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_settings","table":"\"better_supabase\".\"accounting_settings\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_accounts","table":"\"better_supabase\".\"accounting_accounts\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_account_roles","table":"\"better_supabase\".\"accounting_account_roles\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_posting_setup","table":"\"better_supabase\".\"accounting_posting_setup\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_posting_gaps","table":"\"better_supabase\".\"accounting_posting_gaps\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_rgs_mappings","table":"\"better_supabase\".\"accounting_rgs_mappings\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_import_reports","table":"\"better_supabase\".\"accounting_import_reports\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_journals","table":"\"better_supabase\".\"accounting_journals\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_periods","table":"\"better_supabase\".\"accounting_periods\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_entries","table":"\"better_supabase\".\"accounting_entries\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_entry_lines","table":"\"better_supabase\".\"accounting_entry_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_dimensions","table":"\"better_supabase\".\"accounting_dimensions\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_dimension_values","table":"\"better_supabase\".\"accounting_dimension_values\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_dimension_defaults","table":"\"better_supabase\".\"accounting_dimension_defaults\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_dimension_rules","table":"\"better_supabase\".\"accounting_dimension_rules\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_dimension_blocks","table":"\"better_supabase\".\"accounting_dimension_blocks\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_allocation_rules","table":"\"better_supabase\".\"accounting_allocation_rules\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_allocation_targets","table":"\"better_supabase\".\"accounting_allocation_targets\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_allocation_runs","table":"\"better_supabase\".\"accounting_allocation_runs\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_consolidation_settings","table":"\"better_supabase\".\"accounting_consolidation_settings\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_entities","table":"\"better_supabase\".\"accounting_entities\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_interentity_accounts","table":"\"better_supabase\".\"accounting_interentity_accounts\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_interentity_links","table":"\"better_supabase\".\"accounting_interentity_links\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_consolidation_rates","table":"\"better_supabase\".\"accounting_consolidation_rates\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_consolidation_groups","table":"\"better_supabase\".\"accounting_consolidation_groups\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_consolidation_members","table":"\"better_supabase\".\"accounting_consolidation_members\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_fx_rates","table":"\"better_supabase\".\"accounting_fx_rates\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_opening_balances","table":"\"better_supabase\".\"accounting_opening_balances\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_budgets","table":"\"better_supabase\".\"accounting_budgets\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_budget_lines","table":"\"better_supabase\".\"accounting_budget_lines\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_acknowledgements()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"acknowledgements","level":4,"operations":{"read":"acknowledgements.read","manage":"acknowledgements.manage","acknowledge":"acknowledgements.acknowledge"},"tables":[
  {"name":"better_supabase.acknowledgement_assignments","table":"\"better_supabase\".\"acknowledgement_assignments\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.acknowledgements","table":"\"better_supabase\".\"acknowledgements\"","user":"user_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.acknowledgement_notices","table":"\"better_supabase\".\"acknowledgement_notices\"","user":"user_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_activities()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"activities","level":4,"operations":{"read":"activities.read","write":"activities.write","manage":"activities.manage","readRestricted":"activities.read_restricted"},"tables":[
  {"name":"better_supabase.activities","table":"\"better_supabase\".\"activities\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.activity_subjects","table":"\"better_supabase\".\"activity_subjects\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_advisories()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"advisories","level":4,"operations":{"read":"advisories.read","write":"advisories.write","publish":"advisories.publish"},"tables":[
  {"name":"better_supabase.advisory_products","table":"\"better_supabase\".\"advisory_products\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.advisory_product_versions","table":"\"better_supabase\".\"advisory_product_versions\"","tenant":"tenant_id"},
  {"name":"better_supabase.sbom_components","table":"\"better_supabase\".\"sbom_components\"","tenant":"tenant_id"},
  {"name":"better_supabase.vulnerabilities","table":"\"better_supabase\".\"vulnerabilities\"","tenant":"tenant_id"},
  {"name":"better_supabase.vex_statements","table":"\"better_supabase\".\"vex_statements\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.advisories","table":"\"better_supabase\".\"advisories\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.advisory_vulnerabilities","table":"\"better_supabase\".\"advisory_vulnerabilities\"","tenant":"tenant_id"},
  {"name":"better_supabase.advisory_revisions","table":"\"better_supabase\".\"advisory_revisions\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_agent_checkout()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"agent-checkout","level":3,"operations":{"read":"agent_checkout.read","write":"agent_checkout.write","manage":"agent_checkout.manage"},"tables":[
  {"name":"better_supabase.checkout_sessions","table":"\"better_supabase\".\"checkout_sessions\"","user":"created_by","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.agent_mandates","table":"\"better_supabase\".\"agent_mandates\"","user":"created_by","tenant":"tenant_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_agents()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"agents","level":3,"operations":{"read":"agents.read","create":"agents.write","publish":"agents.publish","moderate":"agents.moderate"},"tables":[
  {"name":"better_supabase.agents","table":"\"better_supabase\".\"agents\"","user":"owner_id","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.agent_installs","table":"\"better_supabase\".\"agent_installs\"","user":"user_id","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.agent_ratings","table":"\"better_supabase\".\"agent_ratings\"","user":"user_id","restore":false},
  {"name":"better_supabase.agent_versions","table":"\"better_supabase\".\"agent_versions\"","tenant":"tenant_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_ai_cache()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"ai-cache","level":0,"tables":[
  {"name":"better_supabase.ai_cache_entries","table":"\"better_supabase\".\"ai_cache_entries\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_ai_chat()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"ai-chat","level":3,"operations":{"read":"ai_chat.read","create":"ai_chat.create","share":"ai_chat.share","moderate":"ai_chat.moderate","manage":"ai_chat.manage"},"tables":[
  {"name":"better_supabase.ai_projects","table":"\"better_supabase\".\"ai_projects\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.ai_chats","table":"\"better_supabase\".\"ai_chats\"","user":"owner_id","tenant":"tenant_id","omit":["search_tsv"],"record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.ai_chat_participants","table":"\"better_supabase\".\"ai_chat_participants\"","user":"user_id"},
  {"name":"better_supabase.ai_chat_links","table":"\"better_supabase\".\"ai_chat_links\"","user":"created_by","omit":["salt"]},
  {"name":"better_supabase.ai_messages","table":"\"better_supabase\".\"ai_messages\"","user":"owner_id","omit":["search_tsv"]},
  {"name":"better_supabase.ai_runs","table":"\"better_supabase\".\"ai_runs\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.ai_tool_approvals","table":"\"better_supabase\".\"ai_tool_approvals\"","user":"owner_id","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.ai_tool_policies","table":"\"better_supabase\".\"ai_tool_policies\"","tenant":"tenant_id"},
  {"name":"better_supabase.ai_pending_inputs","table":"\"better_supabase\".\"ai_pending_inputs\"","user":"owner_id"},
  {"name":"better_supabase.ai_message_feedback","table":"\"better_supabase\".\"ai_message_feedback\"","user":"user_id"},
  {"name":"better_supabase.ai_notice_receipts","table":"\"better_supabase\".\"ai_notice_receipts\"","user":"user_id"},
  {"name":"better_supabase.ai_chat_shares","table":"\"better_supabase\".\"ai_chat_shares\"","user":"created_by","omit":["token_hash"]},
  {"name":"better_supabase.ai_moderation_events","table":"\"better_supabase\".\"ai_moderation_events\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.ai_run_steps","table":"\"better_supabase\".\"ai_run_steps\"","user":"owner_id"},
  {"name":"better_supabase.ai_run_events","table":"\"better_supabase\".\"ai_run_events\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.ai_run_handoffs","table":"\"better_supabase\".\"ai_run_handoffs\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.ai_sandboxes","table":"\"better_supabase\".\"ai_sandboxes\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.ai_harness_sessions","table":"\"better_supabase\".\"ai_harness_sessions\"","user":"owner_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_ai_evals()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"ai-evals","level":0,"tables":[
  {"name":"better_supabase.eval_datasets","table":"\"better_supabase\".\"eval_datasets\"","tenant":"tenant_id"},
  {"name":"better_supabase.eval_runs","table":"\"better_supabase\".\"eval_runs\"","tenant":"tenant_id"},
  {"name":"better_supabase.eval_calibrations","table":"\"better_supabase\".\"eval_calibrations\"","tenant":"tenant_id"},
  {"name":"better_supabase.eval_monitors","table":"\"better_supabase\".\"eval_monitors\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_ai_files()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"ai-files","level":4,"operations":{"upload":"ai_files.upload","manage":"ai_files.manage"},"tables":[
  {"name":"better_supabase.ai_files","table":"\"better_supabase\".\"ai_files\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.ai_documents","table":"\"better_supabase\".\"ai_documents\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.ai_suggestions","table":"\"better_supabase\".\"ai_suggestions\"","user":"created_by"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_ai_guardrails()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"ai-guardrails","level":0,"tables":[
  {"name":"better_supabase.guardrail_policies","table":"\"better_supabase\".\"guardrail_policies\"","tenant":"tenant_id"},
  {"name":"better_supabase.guardrail_decisions","table":"\"better_supabase\".\"guardrail_decisions\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_ai_keys()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"ai-keys","level":3,"operations":{"use":"ai_keys.use","manage":"ai_keys.manage"},"tables":[
  {"name":"better_supabase.ai_provider_keys","table":"\"better_supabase\".\"ai_provider_keys\"","tenant":"tenant_id","restore":false,"omit":["credential_ref"],"credentials":[{"column":"credential_ref"}]},
  {"name":"better_supabase.ai_batches","table":"\"better_supabase\".\"ai_batches\"","user":"user_id","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.ai_batch_items","table":"\"better_supabase\".\"ai_batch_items\"","tenant":"tenant_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_ai_schedules()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"ai-schedules","level":3,"operations":{"create":"ai_schedules.write","manage":"ai_schedules.manage"},"tables":[
  {"name":"better_supabase.ai_scheduled_tasks","table":"\"better_supabase\".\"ai_scheduled_tasks\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.ai_task_runs","table":"\"better_supabase\".\"ai_task_runs\"","user":"user_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_announcements()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"announcements","level":3,"operations":{"manage":"announcements.manage"},"tables":[
  {"name":"better_supabase.announcement_dismissals","table":"\"better_supabase\".\"announcement_dismissals\"","user":"user_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_api_keys()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"api-keys","level":3,"operations":{"manage":"api_keys.manage","own":"api_keys.own"},"tables":[
  {"name":"better_supabase.api_keys","table":"\"better_supabase\".\"api_keys\"","tenant":"tenant_id","export":false,"restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_appraisals()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"appraisals","level":4,"operations":{"read":"appraisals.read","review":"appraisals.review","manage":"appraisals.manage"},"tables":[
  {"name":"better_supabase.appraisal_cycles","table":"\"better_supabase\".\"appraisal_cycles\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.appraisals","table":"\"better_supabase\".\"appraisals\"","user":"appraisee_id","tenant":"tenant_id"},
  {"name":"better_supabase.appraisal_reviews","table":"\"better_supabase\".\"appraisal_reviews\"","user":"reviewer_id","tenant":"tenant_id"},
  {"name":"better_supabase.appraisal_calibrations","table":"\"better_supabase\".\"appraisal_calibrations\"","user":"calibrated_by","tenant":"tenant_id"},
  {"name":"better_supabase.appraisal_competencies","table":"\"better_supabase\".\"appraisal_competencies\"","tenant":"tenant_id"},
  {"name":"better_supabase.appraisal_review_ratings","table":"\"better_supabase\".\"appraisal_review_ratings\"","tenant":"tenant_id"},
  {"name":"better_supabase.appraisal_goals","table":"\"better_supabase\".\"appraisal_goals\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_approvals()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"approvals","level":3,"operations":{"read":"approvals.read","request":"approvals.request","manage":"approvals.manage"},"tables":[
  {"name":"better_supabase.approval_requests","table":"\"better_supabase\".\"approval_requests\"","user":"requested_by","tenant":"tenant_id","restore":false,"record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.approval_decisions","table":"\"better_supabase\".\"approval_decisions\"","user":"approver","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.approval_items","table":"\"better_supabase\".\"approval_items\"","user":"decided_by","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.approval_links","table":"\"better_supabase\".\"approval_links\"","user":"approver","tenant":"tenant_id","export":false,"restore":false,"omit":["token_hash"]},
  {"name":"better_supabase.approval_policies","table":"\"better_supabase\".\"approval_policies\"","user":"created_by","tenant":"tenant_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_assets()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"assets","level":3,"operations":{"read":"assets.read","manage":"assets.manage","assign":"assets.assign"},"tables":[
  {"name":"better_supabase.asset_locations","table":"\"better_supabase\".\"asset_locations\"","tenant":"tenant_id"},
  {"name":"better_supabase.assets","table":"\"better_supabase\".\"assets\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.asset_assignments","table":"\"better_supabase\".\"asset_assignments\"","tenant":"tenant_id"},
  {"name":"better_supabase.asset_vehicles","table":"\"better_supabase\".\"asset_vehicles\"","tenant":"tenant_id"},
  {"name":"better_supabase.asset_vehicle_reports","table":"\"better_supabase\".\"asset_vehicle_reports\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.asset_depreciations","table":"\"better_supabase\".\"asset_depreciations\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_assignment()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"assignment","level":4,"operations":{"read":"assignment.read","manage":"assignment.manage","assign":"assignment.assign"},"tables":[
  {"name":"better_supabase.assignment_queues","table":"\"better_supabase\".\"assignment_queues\"","tenant":"tenant_id"},
  {"name":"better_supabase.assignment_queue_members","table":"\"better_supabase\".\"assignment_queue_members\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.assignments","table":"\"better_supabase\".\"assignments\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_attachments()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"attachments","level":3,"operations":{"read":"attachments.read","upload":"attachments.upload","manage":"attachments.manage"},"tables":[
  {"name":"better_supabase.attachments","table":"\"better_supabase\".\"attachments\"","user":"uploaded_by","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.attachment_document_types","table":"\"better_supabase\".\"attachment_document_types\"","tenant":"tenant_id"},
  {"name":"better_supabase.attachment_versions","table":"\"better_supabase\".\"attachment_versions\"","user":"uploaded_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_attendance()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"attendance","level":3,"operations":{"read":"attendance.read","record":"attendance.record","manage":"attendance.manage"},"tables":[
  {"name":"better_supabase.attendance_records","table":"\"better_supabase\".\"attendance_records\"","user":"user_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_audit()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"audit","level":0,"operations":{"read":"audit.read","readAll":"audit.read","revert":"audit.revert"},"tables":[
  {"name":"better_supabase.audit_events","table":"\"better_supabase\".\"audit_events\"","user":"actor_id","tenant":"tenant_id","purge":false,"restore":false,"omit":["old_record","new_record","impersonated_by","impersonation_reason","support_session_id"]}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_automations()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"automations","level":3,"operations":{"read":"automations.read","write":"automations.write","publish":"automations.publish","manage":"automations.manage"},"tables":[
  {"name":"better_supabase.automations","table":"\"better_supabase\".\"automations\"","tenant":"tenant_id"},
  {"name":"better_supabase.automation_versions","table":"\"better_supabase\".\"automation_versions\"","tenant":"tenant_id"},
  {"name":"better_supabase.automation_evaluations","table":"\"better_supabase\".\"automation_evaluations\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.automation_occurrences","table":"\"better_supabase\".\"automation_occurrences\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_banking()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"banking","level":3,"operations":{"read":"banking.read","import":"banking.import","reconcile":"banking.reconcile","manage":"banking.manage"},"tables":[
  {"name":"better_supabase.bank_accounts","table":"\"better_supabase\".\"bank_accounts\"","tenant":"tenant_id"},
  {"name":"better_supabase.bank_rules","table":"\"better_supabase\".\"bank_rules\"","tenant":"tenant_id"},
  {"name":"better_supabase.bank_statements","table":"\"better_supabase\".\"bank_statements\"","tenant":"tenant_id"},
  {"name":"better_supabase.bank_transactions","table":"\"better_supabase\".\"bank_transactions\"","tenant":"tenant_id"},
  {"name":"better_supabase.bank_matches","table":"\"better_supabase\".\"bank_matches\"","tenant":"tenant_id"},
  {"name":"better_supabase.bank_connections","table":"\"better_supabase\".\"bank_connections\"","tenant":"tenant_id","omit":["credential_ref"],"credentials":[{"column":"credential_ref"}]},
  {"name":"better_supabase.payment_batches","table":"\"better_supabase\".\"payment_batches\"","tenant":"tenant_id"},
  {"name":"better_supabase.payment_batch_items","table":"\"better_supabase\".\"payment_batch_items\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_billable_time()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"billable-time","level":5,"operations":{"read":"billable_time.read","manage":"billable_time.manage","invoice":"billable_time.invoice","approve":"billable_time.approve"},"tables":[
  {"name":"better_supabase.time_rates","table":"\"better_supabase\".\"time_rates\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.time_invoice_entries","table":"\"better_supabase\".\"time_invoice_entries\"","tenant":"tenant_id"},
  {"name":"better_supabase.hours_cards","table":"\"better_supabase\".\"hours_cards\"","user":"created_by","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.hours_card_debits","table":"\"better_supabase\".\"hours_card_debits\"","tenant":"tenant_id"},
  {"name":"better_supabase.hours_approvals","table":"\"better_supabase\".\"hours_approvals\"","user":"requested_by","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.hours_approval_entries","table":"\"better_supabase\".\"hours_approval_entries\"","tenant":"tenant_id"},
  {"name":"better_supabase.billing_charge_rules","table":"\"better_supabase\".\"billing_charge_rules\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.billing_charges","table":"\"better_supabase\".\"billing_charges\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_billing()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"billing","level":3,"operations":{"read":"billing.read","manage":"billing.manage","readAll":"billing.read","offerContract":"billing.contracts.offer","acceptContract":"billing.contracts.accept","commissionStatus":"billing.commission.status"},"tables":[
  {"name":"better_supabase.billing_native_subscriptions","table":"\"better_supabase\".\"billing_native_subscriptions\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.billing_customers","table":"\"better_supabase\".\"billing_customers\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.billing_subscriptions","table":"\"better_supabase\".\"billing_subscriptions\"","tenant":"tenant_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_bookings()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"bookings","level":3,"operations":{"manage":"bookings.manage","create":"bookings.create","read":"bookings.read"},"tables":[
  {"name":"better_supabase.booking_resources","table":"\"better_supabase\".\"booking_resources\"","tenant":"tenant_id"},
  {"name":"better_supabase.booking_availability","table":"\"better_supabase\".\"booking_availability\"","tenant":"tenant_id"},
  {"name":"better_supabase.booking_exceptions","table":"\"better_supabase\".\"booking_exceptions\"","tenant":"tenant_id"},
  {"name":"better_supabase.booking_services","table":"\"better_supabase\".\"booking_services\"","tenant":"tenant_id"},
  {"name":"better_supabase.bookings","table":"\"better_supabase\".\"bookings\"","user":"customer_id","tenant":"tenant_id"},
  {"name":"better_supabase.booking_seats","table":"\"better_supabase\".\"booking_seats\"","tenant":"tenant_id"},
  {"name":"better_supabase.booking_resource_links","table":"\"better_supabase\".\"booking_resource_links\"","tenant":"tenant_id"},
  {"name":"better_supabase.booking_policies","table":"\"better_supabase\".\"booking_policies\"","tenant":"tenant_id"},
  {"name":"better_supabase.booking_charges","table":"\"better_supabase\".\"booking_charges\"","tenant":"tenant_id"},
  {"name":"better_supabase.booking_waitlist_entries","table":"\"better_supabase\".\"booking_waitlist_entries\"","user":"customer_id","tenant":"tenant_id"},
  {"name":"better_supabase.booking_pencils","table":"\"better_supabase\".\"booking_pencils\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.booking_loan_cars","table":"\"better_supabase\".\"booking_loan_cars\"","user":"created_by","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_bulk_actions()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"bulk-actions","level":3,"operations":{"run":"bulk_actions.run"},"tables":[
  {"name":"better_supabase.bulk_runs","table":"\"better_supabase\".\"bulk_runs\"","user":"created_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_calendar()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"calendar","level":3,"operations":{"manage":"calendar.manage","write":"calendar.write","read":"calendar.read"},"tables":[
  {"name":"better_supabase.calendars","table":"\"better_supabase\".\"calendars\"","tenant":"tenant_id"},
  {"name":"better_supabase.calendar_events","table":"\"better_supabase\".\"calendar_events\"","user":"created_by","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.calendar_attendees","table":"\"better_supabase\".\"calendar_attendees\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.calendar_event_alarms","table":"\"better_supabase\".\"calendar_event_alarms\"","tenant":"tenant_id"},
  {"name":"better_supabase.calendar_working_hours","table":"\"better_supabase\".\"calendar_working_hours\"","user":"user_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_campaigns()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"campaigns","level":5,"operations":{"read":"campaigns.read","write":"campaigns.write","send":"campaigns.send","manage":"campaigns.manage"},"tables":[
  {"name":"better_supabase.campaigns","table":"\"better_supabase\".\"campaigns\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.campaign_recipients","table":"\"better_supabase\".\"campaign_recipients\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.campaign_suppressions","table":"\"better_supabase\".\"campaign_suppressions\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.campaign_conversions","table":"\"better_supabase\".\"campaign_conversions\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.campaign_test_sends","table":"\"better_supabase\".\"campaign_test_sends\"","user":"sent_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_care_plans()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"care-plans","level":4,"operations":{"read":"care_plans.read","write":"care_plans.write","evaluate":"care_plans.evaluate","publish":"care_plans.publish","manage":"care_plans.manage"},"tables":[
  {"name":"better_supabase.care_plans","table":"\"better_supabase\".\"care_plans\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.care_plan_problems","table":"\"better_supabase\".\"care_plan_problems\"","tenant":"tenant_id"},
  {"name":"better_supabase.care_plan_goals","table":"\"better_supabase\".\"care_plan_goals\"","tenant":"tenant_id"},
  {"name":"better_supabase.care_plan_actions","table":"\"better_supabase\".\"care_plan_actions\"","tenant":"tenant_id"},
  {"name":"better_supabase.care_plan_evaluations","table":"\"better_supabase\".\"care_plan_evaluations\"","user":"author_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_cases()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"cases","level":5,"operations":{"read":"cases.read","create":"cases.create","write":"cases.write","close":"cases.close","manage":"cases.manage"},"tables":[
  {"name":"better_supabase.case_kinds","table":"\"better_supabase\".\"case_kinds\"","tenant":"tenant_id"},
  {"name":"better_supabase.cases","table":"\"better_supabase\".\"cases\"","tenant":"tenant_id"},
  {"name":"better_supabase.case_actions","table":"\"better_supabase\".\"case_actions\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_catalog()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"catalog","level":3,"operations":{"manage":"catalog.manage","read":"catalog.read"},"tables":[
  {"name":"better_supabase.products","table":"\"better_supabase\".\"products\"","tenant":"tenant_id"},
  {"name":"better_supabase.product_options","table":"\"better_supabase\".\"product_options\"","tenant":"tenant_id"},
  {"name":"better_supabase.product_option_values","table":"\"better_supabase\".\"product_option_values\"","tenant":"tenant_id"},
  {"name":"better_supabase.product_variants","table":"\"better_supabase\".\"product_variants\"","tenant":"tenant_id"},
  {"name":"better_supabase.product_variant_values","table":"\"better_supabase\".\"product_variant_values\"","tenant":"tenant_id"},
  {"name":"better_supabase.catalog_price_lists","table":"\"better_supabase\".\"catalog_price_lists\"","tenant":"tenant_id"},
  {"name":"better_supabase.product_prices","table":"\"better_supabase\".\"product_prices\"","tenant":"tenant_id"},
  {"name":"better_supabase.catalog_categories","table":"\"better_supabase\".\"catalog_categories\"","tenant":"tenant_id"},
  {"name":"better_supabase.product_categories","table":"\"better_supabase\".\"product_categories\"","tenant":"tenant_id"},
  {"name":"better_supabase.product_collections","table":"\"better_supabase\".\"product_collections\"","tenant":"tenant_id"},
  {"name":"better_supabase.collection_products","table":"\"better_supabase\".\"collection_products\"","tenant":"tenant_id"},
  {"name":"better_supabase.catalog_storefronts","table":"\"better_supabase\".\"catalog_storefronts\"","tenant":"tenant_id"},
  {"name":"better_supabase.catalog_channels","table":"\"better_supabase\".\"catalog_channels\"","tenant":"tenant_id"},
  {"name":"better_supabase.catalog_channel_products","table":"\"better_supabase\".\"catalog_channel_products\"","tenant":"tenant_id"},
  {"name":"better_supabase.product_translations","table":"\"better_supabase\".\"product_translations\"","tenant":"tenant_id"},
  {"name":"better_supabase.product_variant_translations","table":"\"better_supabase\".\"product_variant_translations\"","tenant":"tenant_id"},
  {"name":"better_supabase.product_media","table":"\"better_supabase\".\"product_media\"","tenant":"tenant_id"},
  {"name":"better_supabase.product_identifiers","table":"\"better_supabase\".\"product_identifiers\"","tenant":"tenant_id"},
  {"name":"better_supabase.product_relations","table":"\"better_supabase\".\"product_relations\"","tenant":"tenant_id"},
  {"name":"better_supabase.supplier_items","table":"\"better_supabase\".\"supplier_items\"","tenant":"tenant_id"},
  {"name":"better_supabase.supplier_item_mappings","table":"\"better_supabase\".\"supplier_item_mappings\"","tenant":"tenant_id"},
  {"name":"better_supabase.product_bundle_items","table":"\"better_supabase\".\"product_bundle_items\"","tenant":"tenant_id"},
  {"name":"better_supabase.discount_groups","table":"\"better_supabase\".\"discount_groups\"","tenant":"tenant_id"},
  {"name":"better_supabase.discount_group_parties","table":"\"better_supabase\".\"discount_group_parties\"","tenant":"tenant_id"},
  {"name":"better_supabase.discount_rules","table":"\"better_supabase\".\"discount_rules\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_channels()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"channels","level":5,"operations":{"read":"messages.read","create":"channels.create","manage":"channels.manage"},"tables":[
  {"name":"better_supabase.channels","table":"\"better_supabase\".\"channels\"","user":"created_by","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_chat_sdk_state()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"chat-sdk-state","level":1,"tables":[
  {"name":"better_supabase.chat_installations","table":"\"better_supabase\".\"chat_installations\"","tenant":"tenant_id","purge":false,"omit":["credential_ref"],"credentials":[{"column":"credential_ref"}]}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_clinical_decision_support()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"clinical-decision-support","level":5,"operations":{"read":"clinical_decision_support.read","write":"clinical_decision_support.write","manage":"clinical_decision_support.manage"},"tables":[
  {"name":"better_supabase.care_rules","table":"\"better_supabase\".\"care_rules\"","tenant":"tenant_id"},
  {"name":"better_supabase.care_alerts","table":"\"better_supabase\".\"care_alerts\"","user":"decided_by","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_collections()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"collections","level":4,"operations":{"read":"collections.read","write":"collections.write","share":"collections.share"},"tables":[
  {"name":"better_supabase.subject_collections","table":"\"better_supabase\".\"subject_collections\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.subject_collection_entries","table":"\"better_supabase\".\"subject_collection_entries\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.collection_favorites","table":"\"better_supabase\".\"collection_favorites\"","user":"user_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.collection_star_folders","table":"\"better_supabase\".\"collection_star_folders\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.saved_items","table":"\"better_supabase\".\"saved_items\"","user":"user_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_comments()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"comments","level":5,"operations":{"read":"messages.read","create":"messages.send","moderate":"messages.moderate"},"tables":[
  {"name":"better_supabase.comment_tasks","table":"\"better_supabase\".\"comment_tasks\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_commissions()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"commissions","level":4,"operations":{"read":"commissions.read","write":"commissions.write","manage":"commissions.manage"},"tables":[
  {"name":"better_supabase.commission_plans","table":"\"better_supabase\".\"commission_plans\"","tenant":"tenant_id"},
  {"name":"better_supabase.commission_plan_versions","table":"\"better_supabase\".\"commission_plan_versions\"","tenant":"tenant_id"},
  {"name":"better_supabase.commission_payout_plans","table":"\"better_supabase\".\"commission_payout_plans\"","tenant":"tenant_id"},
  {"name":"better_supabase.commission_payout_assignments","table":"\"better_supabase\".\"commission_payout_assignments\"","user":"seller_id","tenant":"tenant_id"},
  {"name":"better_supabase.commission_clawbacks","table":"\"better_supabase\".\"commission_clawbacks\"","user":"seller_id","tenant":"tenant_id"},
  {"name":"better_supabase.commission_assignments","table":"\"better_supabase\".\"commission_assignments\"","user":"seller_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.commissions","table":"\"better_supabase\".\"commissions\"","user":"seller_id","tenant":"tenant_id"},
  {"name":"better_supabase.commission_statements","table":"\"better_supabase\".\"commission_statements\"","user":"seller_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_compliance()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"compliance","level":5,"operations":{"read":"compliance.read","manage":"compliance.manage","collect":"compliance.collect"},"tables":[
  {"name":"better_supabase.control_frameworks","table":"\"better_supabase\".\"control_frameworks\"","tenant":"tenant_id"},
  {"name":"better_supabase.controls","table":"\"better_supabase\".\"controls\"","tenant":"tenant_id"},
  {"name":"better_supabase.control_evidence","table":"\"better_supabase\".\"control_evidence\"","user":"collected_by","tenant":"tenant_id"},
  {"name":"better_supabase.evidence_tasks","table":"\"better_supabase\".\"evidence_tasks\"","tenant":"tenant_id"},
  {"name":"better_supabase.compliance_policies","table":"\"better_supabase\".\"compliance_policies\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_connections()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"connections","level":3,"operations":{"read":"connections.read","manage":"connections.manage"},"tables":[
  {"name":"better_supabase.connections","table":"\"better_supabase\".\"connections\"","user":"user_id","tenant":"tenant_id","omit":["refresh_claim","credential_ref"],"credentials":[{"column":"credential_ref"}]},
  {"name":"better_supabase.connection_syncs","table":"\"better_supabase\".\"connection_syncs\"","tenant":"tenant_id","omit":["claim"]},
  {"name":"better_supabase.connection_mappings","table":"\"better_supabase\".\"connection_mappings\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_connectors()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"connectors","level":3,"operations":{"read":"connectors.read","use":"connectors.use","manage":"connectors.manage"},"tables":[
  {"name":"better_supabase.connector_servers","table":"\"better_supabase\".\"connector_servers\"","tenant":"tenant_id","restore":false,"omit":["credential_ref"],"credentials":[{"column":"credential_ref"}]},
  {"name":"better_supabase.connector_grants","table":"\"better_supabase\".\"connector_grants\"","user":"user_id","tenant":"tenant_id","restore":false,"omit":["credential_ref"],"credentials":[{"column":"credential_ref","user":"user_id"}]},
  {"name":"better_supabase.connector_sessions","table":"\"better_supabase\".\"connector_sessions\"","user":"user_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_consents()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"consents","level":4,"operations":{"read":"consents.read","record":"consents.record","manage":"consents.manage"},"tables":[
  {"name":"better_supabase.consent_purposes","table":"\"better_supabase\".\"consent_purposes\"","tenant":"tenant_id"},
  {"name":"better_supabase.consents","table":"\"better_supabase\".\"consents\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.consent_signals","table":"\"better_supabase\".\"consent_signals\"","user":"created_by","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.consent_receipts","table":"\"better_supabase\".\"consent_receipts\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_contacts()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"contacts","level":3,"operations":{"read":"contacts.read","write":"contacts.write","manage":"contacts.manage","approveSupplier":"contacts.approve_supplier"},"tables":[
  {"name":"better_supabase.companies","table":"\"better_supabase\".\"companies\"","tenant":"tenant_id"},
  {"name":"better_supabase.people","table":"\"better_supabase\".\"people\"","tenant":"tenant_id"},
  {"name":"better_supabase.company_people","table":"\"better_supabase\".\"company_people\"","tenant":"tenant_id"},
  {"name":"better_supabase.payment_terms","table":"\"better_supabase\".\"payment_terms\"","tenant":"tenant_id"},
  {"name":"better_supabase.document_delivery_preferences","table":"\"better_supabase\".\"document_delivery_preferences\"","tenant":"tenant_id"},
  {"name":"better_supabase.person_identities","table":"\"better_supabase\".\"person_identities\"","tenant":"tenant_id"},
  {"name":"better_supabase.party_locations","table":"\"better_supabase\".\"party_locations\"","tenant":"tenant_id"},
  {"name":"better_supabase.party_bank_accounts","table":"\"better_supabase\".\"party_bank_accounts\"","tenant":"tenant_id"},
  {"name":"better_supabase.party_channels","table":"\"better_supabase\".\"party_channels\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_content()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"content","level":4,"operations":{"read":"content.read","write":"content.write","publish":"content.publish"},"tables":[
  {"name":"better_supabase.content_entries","table":"\"better_supabase\".\"content_entries\"","user":"author_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_contracts()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"contracts","level":5,"operations":{"read":"contracts.read","write":"contracts.write","manage":"contracts.manage","revise":"contracts.revise","override":"contracts.override"},"tables":[
  {"name":"better_supabase.contracts","table":"\"better_supabase\".\"contracts\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.contract_obligations","table":"\"better_supabase\".\"contract_obligations\"","tenant":"tenant_id"},
  {"name":"better_supabase.contract_coverages","table":"\"better_supabase\".\"contract_coverages\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.contract_assets","table":"\"better_supabase\".\"contract_assets\"","tenant":"tenant_id"},
  {"name":"better_supabase.coverage_decisions","table":"\"better_supabase\".\"coverage_decisions\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_courses()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"courses","level":4,"operations":{"read":"courses.read","enroll":"courses.enroll","manage":"courses.manage"},"tables":[
  {"name":"better_supabase.courses","table":"\"better_supabase\".\"courses\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.course_modules","table":"\"better_supabase\".\"course_modules\"","tenant":"tenant_id"},
  {"name":"better_supabase.course_lessons","table":"\"better_supabase\".\"course_lessons\"","tenant":"tenant_id"},
  {"name":"better_supabase.course_lesson_progress","table":"\"better_supabase\".\"course_lesson_progress\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.course_certificates","table":"\"better_supabase\".\"course_certificates\"","user":"user_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_credits()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"credits","level":4,"operations":{"read":"credits.read","manage":"credits.manage","grant":"credits.grant"},"tables":[
  {"name":"better_supabase.credit_accounts","table":"\"better_supabase\".\"credit_accounts\"","tenant":"tenant_id"},
  {"name":"better_supabase.credit_grants","table":"\"better_supabase\".\"credit_grants\"","tenant":"tenant_id"},
  {"name":"better_supabase.credit_transactions","table":"\"better_supabase\".\"credit_transactions\"","tenant":"tenant_id"},
  {"name":"better_supabase.credit_allowances","table":"\"better_supabase\".\"credit_allowances\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_custom_fields()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"custom-fields","level":3,"operations":{"manage":"custom_fields.manage","read":"custom_fields.read","sensitive":"custom_fields.read_sensitive"},"tables":[
  {"name":"better_supabase.field_definitions","table":"\"better_supabase\".\"field_definitions\"","tenant":"tenant_id"},
  {"name":"better_supabase.field_values","table":"\"better_supabase\".\"field_values\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_custom_objects()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"custom-objects","level":3,"operations":{"read":"custom_objects.read","write":"custom_objects.write","manage":"custom_objects.manage"},"tables":[
  {"name":"better_supabase.custom_objects","table":"\"better_supabase\".\"custom_objects\"","tenant":"tenant_id"},
  {"name":"better_supabase.custom_object_fields","table":"\"better_supabase\".\"custom_object_fields\"","tenant":"tenant_id"},
  {"name":"better_supabase.custom_object_records","table":"\"better_supabase\".\"custom_object_records\"","tenant":"tenant_id"},
  {"name":"better_supabase.custom_object_unique_values","table":"\"better_supabase\".\"custom_object_unique_values\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.custom_object_index_values","table":"\"better_supabase\".\"custom_object_index_values\"","tenant":"tenant_id","export":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_dam()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"dam","level":4,"operations":{"read":"dam.read","write":"dam.write"},"tables":[
  {"name":"better_supabase.dam_usage_rights","table":"\"better_supabase\".\"dam_usage_rights\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.dam_renditions","table":"\"better_supabase\".\"dam_renditions\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_data_lifecycle()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"data-lifecycle","level":3,"operations":{"export":"data_lifecycle.export","delete":"organization.delete","cancelDelete":"organization.delete"},"tables":[
  {"name":"better_supabase.retention_policies","table":"\"better_supabase\".\"retention_policies\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.retention_log","table":"\"better_supabase\".\"retention_log\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.data_subject_requests","table":"\"better_supabase\".\"data_subject_requests\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.fiscal_retention_settings","table":"\"better_supabase\".\"fiscal_retention_settings\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.fiscal_retained","table":"\"better_supabase\".\"fiscal_retained\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.fiscal_archive","table":"\"better_supabase\".\"fiscal_archive\"","tenant":"tenant_id","purge":false,"export":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_deadlines()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"deadlines","level":3,"operations":{"read":"deadlines.read","write":"deadlines.write","manage":"deadlines.manage"},"tables":[
  {"name":"better_supabase.deadlines","table":"\"better_supabase\".\"deadlines\"","user":"satisfied_by","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_deals()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"deals","level":5,"operations":{"read":"deals.read","write":"deals.write","manage":"deals.manage"},"tables":[
  {"name":"better_supabase.deals","table":"\"better_supabase\".\"deals\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.deal_contacts","table":"\"better_supabase\".\"deal_contacts\"","tenant":"tenant_id"},
  {"name":"better_supabase.deal_members","table":"\"better_supabase\".\"deal_members\"","user":"user_id","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.deal_lines","table":"\"better_supabase\".\"deal_lines\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_dispatch()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"dispatch","level":3,"operations":{"read":"dispatch.read","manage":"dispatch.manage","work":"dispatch.work"},"tables":[
  {"name":"better_supabase.work_orders","table":"\"better_supabase\".\"work_orders\"","user":"created_by","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.dispatch_routes","table":"\"better_supabase\".\"dispatch_routes\"","user":"technician_id","tenant":"tenant_id"},
  {"name":"better_supabase.dispatch_route_stops","table":"\"better_supabase\".\"dispatch_route_stops\"","tenant":"tenant_id"},
  {"name":"better_supabase.dispatch_bookings","table":"\"better_supabase\".\"dispatch_bookings\"","user":"technician_id","tenant":"tenant_id"},
  {"name":"better_supabase.dispatch_booking_journals","table":"\"better_supabase\".\"dispatch_booking_journals\"","user":"recorded_by","tenant":"tenant_id"},
  {"name":"better_supabase.work_order_postings","table":"\"better_supabase\".\"work_order_postings\"","user":"posted_by","tenant":"tenant_id"},
  {"name":"better_supabase.dispatch_route_proposals","table":"\"better_supabase\".\"dispatch_route_proposals\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.work_order_phases","table":"\"better_supabase\".\"work_order_phases\"","tenant":"tenant_id"},
  {"name":"better_supabase.work_order_dependencies","table":"\"better_supabase\".\"work_order_dependencies\"","tenant":"tenant_id"},
  {"name":"better_supabase.work_order_parts","table":"\"better_supabase\".\"work_order_parts\"","user":"recorded_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_document_lifecycle()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"document-lifecycle","level":3,"operations":{"read":"document_lifecycle.read","submit":"document_lifecycle.submit","cancel":"document_lifecycle.cancel","amend":"document_lifecycle.amend"},"tables":[
  {"name":"better_supabase.lifecycle_documents","table":"\"better_supabase\".\"lifecycle_documents\"","user":"submitted_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_document_links()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"document-links","level":3,"operations":{"read":"document_links.read","link":"document_links.link","close":"document_links.close"},"tables":[
  {"name":"better_supabase.document_links","table":"\"better_supabase\".\"document_links\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.document_closures","table":"\"better_supabase\".\"document_closures\"","user":"closed_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_document_templates()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"document-templates","level":5,"operations":{"read":"document_templates.read","manage":"document_templates.manage"},"tables":[
  {"name":"better_supabase.document_templates","table":"\"better_supabase\".\"document_templates\"","tenant":"tenant_id"},
  {"name":"better_supabase.document_text_blocks","table":"\"better_supabase\".\"document_text_blocks\"","tenant":"tenant_id"},
  {"name":"better_supabase.rendered_documents","table":"\"better_supabase\".\"rendered_documents\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_documents()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"documents","level":3,"operations":{"read":"documents.read","write":"documents.write","suggest":"documents.suggest","manage":"documents.manage"},"tables":[
  {"name":"better_supabase.documents","table":"\"better_supabase\".\"documents\"","user":"created_by","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.document_updates","table":"\"better_supabase\".\"document_updates\"","user":"actor","tenant":"tenant_id"},
  {"name":"better_supabase.document_snapshots","table":"\"better_supabase\".\"document_snapshots\"","tenant":"tenant_id"},
  {"name":"better_supabase.document_suggestions","table":"\"better_supabase\".\"document_suggestions\"","user":"created_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_domains()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"domains","level":3,"operations":{"read":"domains.read","manage":"domains.manage"},"tables":[
  {"name":"better_supabase.hostnames","table":"\"better_supabase\".\"hostnames\"","tenant":"tenant_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_donations()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"donations","level":4,"operations":{"read":"donations.read","manage":"donations.manage"},"tables":[
  {"name":"better_supabase.donation_funds","table":"\"better_supabase\".\"donation_funds\"","tenant":"tenant_id"},
  {"name":"better_supabase.pledges","table":"\"better_supabase\".\"pledges\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.donation_receipts","table":"\"better_supabase\".\"donation_receipts\"","tenant":"tenant_id"},
  {"name":"better_supabase.donations","table":"\"better_supabase\".\"donations\"","user":"created_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_drive()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"drive","level":5,"operations":{"read":"drive.read","create":"drive.create","manage":"drive.manage"},"tables":[
  {"name":"better_supabase.drive_nodes","table":"\"better_supabase\".\"drive_nodes\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.drive_grants","table":"\"better_supabase\".\"drive_grants\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.drive_drives","table":"\"better_supabase\".\"drive_drives\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.drive_drive_grants","table":"\"better_supabase\".\"drive_drive_grants\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.drive_connections","table":"\"better_supabase\".\"drive_connections\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.drive_node_texts","table":"\"better_supabase\".\"drive_node_texts\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_duplicates()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"duplicates","level":3,"operations":{"read":"duplicates.read","manage":"duplicates.manage","merge":"duplicates.merge"},"tables":[
  {"name":"better_supabase.duplicate_candidates","table":"\"better_supabase\".\"duplicate_candidates\"","tenant":"tenant_id"},
  {"name":"better_supabase.duplicate_merges","table":"\"better_supabase\".\"duplicate_merges\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_e_prescribing()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"e-prescribing","level":5,"operations":{"read":"e_prescribing.read","write":"e_prescribing.write","sign":"e_prescribing.sign","manage":"e_prescribing.manage"},"tables":[
  {"name":"better_supabase.prescriptions","table":"\"better_supabase\".\"prescriptions\"","user":"prescriber_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_employees()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"employees","level":3,"operations":{"read":"employees.read","write":"employees.write","readSensitive":"employees.read_sensitive"},"tables":[
  {"name":"better_supabase.employees","table":"\"better_supabase\".\"employees\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.employee_private_details","table":"\"better_supabase\".\"employee_private_details\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.employee_contracts","table":"\"better_supabase\".\"employee_contracts\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_enrichment()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"enrichment","level":4,"operations":{"read":"enrichment.read","run":"enrichment.run"},"tables":[
  {"name":"better_supabase.enrichments","table":"\"better_supabase\".\"enrichments\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_enrollments()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"enrollments","level":3,"operations":{"read":"enrollments.read","enroll":"enrollments.enroll","manage":"enrollments.manage"},"tables":[
  {"name":"better_supabase.enrollment_programs","table":"\"better_supabase\".\"enrollment_programs\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.enrollments","table":"\"better_supabase\".\"enrollments\"","user":"user_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.enrollment_steps","table":"\"better_supabase\".\"enrollment_steps\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_expenses()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"expenses","level":4,"operations":{"read":"expenses.read","submit":"expenses.submit","approve":"expenses.approve","manage":"expenses.manage"},"tables":[
  {"name":"better_supabase.expense_categories","table":"\"better_supabase\".\"expense_categories\"","tenant":"tenant_id"},
  {"name":"better_supabase.expense_reports","table":"\"better_supabase\".\"expense_reports\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.expense_lines","table":"\"better_supabase\".\"expense_lines\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_field_encryption()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"field-encryption","level":0,"operations":{"manage":"field_encryption.manage"}}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_field_history()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"field-history","level":4,"operations":{"read":"field_history.read"},"tables":[
  {"name":"better_supabase.field_changes","table":"\"better_supabase\".\"field_changes\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_financing()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"financing","level":4,"operations":{"read":"financing.read","manage":"financing.manage"},"tables":[
  {"name":"better_supabase.financing_agreements","table":"\"better_supabase\".\"financing_agreements\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.financing_installments","table":"\"better_supabase\".\"financing_installments\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_flags()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"flags","level":2,"operations":{"manage":"flags.manage"},"tables":[
  {"name":"better_supabase.flag_overrides","table":"\"better_supabase\".\"flag_overrides\"","user":"user_id","tenant":"tenant_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_forecasts()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"forecasts","level":6,"operations":{"read":"forecasts.read","snapshot":"forecasts.snapshot"},"tables":[
  {"name":"better_supabase.forecast_snapshots","table":"\"better_supabase\".\"forecast_snapshots\"","tenant":"tenant_id"},
  {"name":"better_supabase.forecast_snapshot_deals","table":"\"better_supabase\".\"forecast_snapshot_deals\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_forms()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"forms","level":3,"operations":{"read":"forms.read","manage":"forms.manage","submit":"forms.submit","review":"forms.review"},"tables":[
  {"name":"better_supabase.forms","table":"\"better_supabase\".\"forms\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.form_versions","table":"\"better_supabase\".\"form_versions\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.form_submissions","table":"\"better_supabase\".\"form_submissions\"","user":"respondent_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.form_answer_keys","table":"\"better_supabase\".\"form_answer_keys\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_funding()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"funding","level":4,"operations":{"read":"funding.read","write":"funding.write","register":"funding.register","approve":"funding.approve","claim":"funding.claim","manage":"funding.manage"},"tables":[
  {"name":"better_supabase.funding_products","table":"\"better_supabase\".\"funding_products\"","tenant":"tenant_id"},
  {"name":"better_supabase.funding_awards","table":"\"better_supabase\".\"funding_awards\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.funding_deliveries","table":"\"better_supabase\".\"funding_deliveries\"","tenant":"tenant_id"},
  {"name":"better_supabase.funding_claims","table":"\"better_supabase\".\"funding_claims\"","tenant":"tenant_id"},
  {"name":"better_supabase.funding_claim_lines","table":"\"better_supabase\".\"funding_claim_lines\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_goals()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"goals","level":3,"operations":{"read":"goals.read","manage":"goals.manage"},"tables":[
  {"name":"better_supabase.goals","table":"\"better_supabase\".\"goals\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_guests()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"guests","level":3,"operations":{"read":"guests.read","manage":"guests.manage"},"tables":[
  {"name":"better_supabase.guests","table":"\"better_supabase\".\"guests\"","user":"user_id","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.guest_grants","table":"\"better_supabase\".\"guest_grants\"","tenant":"tenant_id","restore":false,"record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_hiring()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"hiring","level":5,"operations":{"read":"hiring.read","write":"hiring.write","manage":"hiring.manage"},"tables":[
  {"name":"better_supabase.job_openings","table":"\"better_supabase\".\"job_openings\"","tenant":"tenant_id"},
  {"name":"better_supabase.applications","table":"\"better_supabase\".\"applications\"","tenant":"tenant_id"},
  {"name":"better_supabase.application_scorecards","table":"\"better_supabase\".\"application_scorecards\"","user":"reviewer_id","tenant":"tenant_id"},
  {"name":"better_supabase.interviews","table":"\"better_supabase\".\"interviews\"","tenant":"tenant_id"},
  {"name":"better_supabase.job_knockout_questions","table":"\"better_supabase\".\"job_knockout_questions\"","tenant":"tenant_id"},
  {"name":"better_supabase.application_knockout_answers","table":"\"better_supabase\".\"application_knockout_answers\"","tenant":"tenant_id"},
  {"name":"better_supabase.application_retention","table":"\"better_supabase\".\"application_retention\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_identities()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"identities","level":0,"tables":[
  {"name":"better_supabase.identity_links","table":"\"better_supabase\".\"identity_links\"","user":"user_id","restore":false},
  {"name":"better_supabase.identity_link_codes","table":"\"better_supabase\".\"identity_link_codes\"","user":"user_id","export":false,"restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_impersonation()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"impersonation","level":3,"operations":{"start":"impersonation.start","read":"impersonation.read","revoke":"impersonation.revoke"},"tables":[
  {"name":"better_supabase.support_sessions","table":"\"better_supabase\".\"support_sessions\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.support_requests","table":"\"better_supabase\".\"support_requests\"","tenant":"tenant_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_imports()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"imports","level":3,"operations":{"manage":"imports.manage"},"tables":[
  {"name":"better_supabase.import_runs","table":"\"better_supabase\".\"import_runs\"","user":"created_by","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.import_records","table":"\"better_supabase\".\"import_records\"","tenant":"tenant_id","restore":false,"record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.import_chunks","table":"\"better_supabase\".\"import_chunks\"","tenant":"tenant_id","export":false,"restore":false},
  {"name":"better_supabase.import_pulls","table":"\"better_supabase\".\"import_pulls\"","tenant":"tenant_id","restore":false,"omit":["claim"]},
  {"name":"better_supabase.import_mappings","table":"\"better_supabase\".\"import_mappings\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.import_dry_run_keys","table":"\"better_supabase\".\"import_dry_run_keys\"","tenant":"tenant_id","restore":false,"record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_inbox()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"inbox","level":5,"operations":{"read":"inbox.read","reply":"inbox.reply","assign":"inbox.assign","manage":"inbox.manage"},"tables":[
  {"name":"better_supabase.inboxes","table":"\"better_supabase\".\"inboxes\"","tenant":"tenant_id"},
  {"name":"better_supabase.inbox_members","table":"\"better_supabase\".\"inbox_members\"","user":"user_id"},
  {"name":"better_supabase.inbox_teams","table":"\"better_supabase\".\"inbox_teams\"","tenant":"tenant_id"},
  {"name":"better_supabase.inbox_team_members","table":"\"better_supabase\".\"inbox_team_members\"","user":"user_id"},
  {"name":"better_supabase.inbox_conversations","table":"\"better_supabase\".\"inbox_conversations\"","tenant":"tenant_id"},
  {"name":"better_supabase.inbox_conversation_events","table":"\"better_supabase\".\"inbox_conversation_events\"","tenant":"tenant_id"},
  {"name":"better_supabase.inbox_message_details","table":"\"better_supabase\".\"inbox_message_details\"","tenant":"tenant_id"},
  {"name":"better_supabase.inbox_message_deliveries","table":"\"better_supabase\".\"inbox_message_deliveries\"","tenant":"tenant_id"},
  {"name":"better_supabase.inbox_inbound_events","table":"\"better_supabase\".\"inbox_inbound_events\"","tenant":"tenant_id","omit":["headers"]},
  {"name":"better_supabase.inbox_message_templates","table":"\"better_supabase\".\"inbox_message_templates\"","tenant":"tenant_id"},
  {"name":"better_supabase.scheduled_inbox_messages","table":"\"better_supabase\".\"scheduled_inbox_messages\"","user":"author_id","tenant":"tenant_id"},
  {"name":"better_supabase.inbox_drafts","table":"\"better_supabase\".\"inbox_drafts\"","user":"author_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_incidents()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"incidents","level":3,"operations":{"read":"incidents.read","write":"incidents.write","manage":"incidents.manage"},"tables":[
  {"name":"better_supabase.incident_status_components","table":"\"better_supabase\".\"incident_status_components\"","tenant":"tenant_id"},
  {"name":"better_supabase.incident_status_component_history","table":"\"better_supabase\".\"incident_status_component_history\"","tenant":"tenant_id"},
  {"name":"better_supabase.incidents","table":"\"better_supabase\".\"incidents\"","tenant":"tenant_id"},
  {"name":"better_supabase.incident_updates","table":"\"better_supabase\".\"incident_updates\"","user":"author_id","tenant":"tenant_id"},
  {"name":"better_supabase.incident_impacts","table":"\"better_supabase\".\"incident_impacts\"","tenant":"tenant_id"},
  {"name":"better_supabase.incident_postmortems","table":"\"better_supabase\".\"incident_postmortems\"","tenant":"tenant_id"},
  {"name":"better_supabase.incident_postmortem_actions","table":"\"better_supabase\".\"incident_postmortem_actions\"","tenant":"tenant_id"},
  {"name":"better_supabase.incident_regulatory_profiles","table":"\"better_supabase\".\"incident_regulatory_profiles\"","tenant":"tenant_id"},
  {"name":"better_supabase.incident_regulatory_filings","table":"\"better_supabase\".\"incident_regulatory_filings\"","user":"submitted_by","tenant":"tenant_id"},
  {"name":"better_supabase.incident_status_pages","table":"\"better_supabase\".\"incident_status_pages\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_incoming_webhooks()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"incoming-webhooks","level":3,"operations":{"create":"webhooks.manage","update":"webhooks.manage","delete":"webhooks.manage","read":"webhooks.read"},"tables":[
  {"name":"better_supabase.incoming_webhooks","table":"\"better_supabase\".\"incoming_webhooks\"","tenant":"tenant","omit":["token_hash","secret","secret_id","previous_secret","previous_secret_id"],"record":{"type":"subject_type","id":"subject_id","tenant":"tenant"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_inspections()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"inspections","level":4,"operations":{"read":"inspections.read","write":"inspections.write","manage":"inspections.manage"},"tables":[
  {"name":"better_supabase.inspection_programs","table":"\"better_supabase\".\"inspection_programs\"","tenant":"tenant_id"},
  {"name":"better_supabase.inspections","table":"\"better_supabase\".\"inspections\"","tenant":"tenant_id"},
  {"name":"better_supabase.inspection_members","table":"\"better_supabase\".\"inspection_members\"","user":"user_id","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.inspection_findings","table":"\"better_supabase\".\"inspection_findings\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_inventory()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"inventory","level":4,"operations":{"manage":"inventory.manage","read":"inventory.read","reserve":"inventory.reserve","purchase":"inventory.purchase"},"tables":[
  {"name":"better_supabase.inventory_locations","table":"\"better_supabase\".\"inventory_locations\"","tenant":"tenant_id"},
  {"name":"better_supabase.stock_levels","table":"\"better_supabase\".\"stock_levels\"","tenant":"tenant_id"},
  {"name":"better_supabase.stock_reservations","table":"\"better_supabase\".\"stock_reservations\"","tenant":"tenant_id"},
  {"name":"better_supabase.stock_transfers","table":"\"better_supabase\".\"stock_transfers\"","tenant":"tenant_id"},
  {"name":"better_supabase.stock_transfer_lines","table":"\"better_supabase\".\"stock_transfer_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.purchase_orders","table":"\"better_supabase\".\"purchase_orders\"","tenant":"tenant_id"},
  {"name":"better_supabase.purchase_order_lines","table":"\"better_supabase\".\"purchase_order_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.purchase_order_tax_lines","table":"\"better_supabase\".\"purchase_order_tax_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.purchase_requisitions","table":"\"better_supabase\".\"purchase_requisitions\"","tenant":"tenant_id"},
  {"name":"better_supabase.purchase_requisition_lines","table":"\"better_supabase\".\"purchase_requisition_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.inventory_receipts","table":"\"better_supabase\".\"inventory_receipts\"","tenant":"tenant_id"},
  {"name":"better_supabase.inventory_receipt_lines","table":"\"better_supabase\".\"inventory_receipt_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.stock_items","table":"\"better_supabase\".\"stock_items\"","tenant":"tenant_id"},
  {"name":"better_supabase.stock_bins","table":"\"better_supabase\".\"stock_bins\"","tenant":"tenant_id"},
  {"name":"better_supabase.stock_lots","table":"\"better_supabase\".\"stock_lots\"","tenant":"tenant_id"},
  {"name":"better_supabase.stock_serials","table":"\"better_supabase\".\"stock_serials\"","tenant":"tenant_id"},
  {"name":"better_supabase.stock_buckets","table":"\"better_supabase\".\"stock_buckets\"","tenant":"tenant_id"},
  {"name":"better_supabase.stock_allocations","table":"\"better_supabase\".\"stock_allocations\"","tenant":"tenant_id"},
  {"name":"better_supabase.stock_counts","table":"\"better_supabase\".\"stock_counts\"","tenant":"tenant_id"},
  {"name":"better_supabase.stock_count_lines","table":"\"better_supabase\".\"stock_count_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.stock_requests","table":"\"better_supabase\".\"stock_requests\"","tenant":"tenant_id"},
  {"name":"better_supabase.purchase_order_line_origins","table":"\"better_supabase\".\"purchase_order_line_origins\"","tenant":"tenant_id"},
  {"name":"better_supabase.supplier_returns","table":"\"better_supabase\".\"supplier_returns\"","tenant":"tenant_id"},
  {"name":"better_supabase.stock_count_rounds","table":"\"better_supabase\".\"stock_count_rounds\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_invitations()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"invitations","level":3,"operations":{"invite":"members.invite","revoke":"members.invite","read":"members.invite","invitePlatform":"platform.invite"},"tables":[
  {"name":"better_supabase.invitations","table":"\"better_supabase\".\"invitations\"","tenant":"tenant_id","restore":false,"omit":["token_hash"]}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_invoices()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"invoices","level":4,"operations":{"read":"invoices.read","write":"invoices.write","manage":"invoices.manage","purchase":"invoices.purchase","overrideMatch":"invoices.override_match","collect":"invoices.collect","approve":"invoices.approve","send":"invoices.send"},"tables":[
  {"name":"better_supabase.invoices","table":"\"better_supabase\".\"invoices\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_lines","table":"\"better_supabase\".\"invoice_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_charges","table":"\"better_supabase\".\"invoice_charges\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_dunning_levels","table":"\"better_supabase\".\"invoice_dunning_levels\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_dunning_runs","table":"\"better_supabase\".\"invoice_dunning_runs\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_dunning_run_items","table":"\"better_supabase\".\"invoice_dunning_run_items\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_dunning_history","table":"\"better_supabase\".\"invoice_dunning_history\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_allocations","table":"\"better_supabase\".\"invoice_allocations\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_open_items","table":"\"better_supabase\".\"invoice_open_items\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_line_sources","table":"\"better_supabase\".\"invoice_line_sources\"","tenant":"tenant_id"},
  {"name":"better_supabase.e_invoice_endpoints","table":"\"better_supabase\".\"e_invoice_endpoints\"","tenant":"tenant_id"},
  {"name":"better_supabase.e_invoice_deliveries","table":"\"better_supabase\".\"e_invoice_deliveries\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_knowledge()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"knowledge","level":3,"operations":{"read":"knowledge.read","write":"knowledge.write","manage":"knowledge.manage"},"tables":[
  {"name":"better_supabase.knowledge_documents","table":"\"better_supabase\".\"knowledge_documents\"","user":"owner_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.knowledge_document_reviews","table":"\"better_supabase\".\"knowledge_document_reviews\"","tenant":"tenant_id"},
  {"name":"better_supabase.knowledge_feedback","table":"\"better_supabase\".\"knowledge_feedback\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.knowledge_collections","table":"\"better_supabase\".\"knowledge_collections\"","tenant":"tenant_id"},
  {"name":"better_supabase.knowledge_collection_grants","table":"\"better_supabase\".\"knowledge_collection_grants\"","user":"user_id","tenant":"tenant_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_lead_scoring()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"lead-scoring","level":5,"tables":[
  {"name":"better_supabase.lead_score_checks","table":"\"better_supabase\".\"lead_score_checks\"","tenant":"tenant_id","export":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_leases()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"leases","level":4,"operations":{"read":"leases.read","manage":"leases.manage","maintain":"leases.maintain"},"tables":[
  {"name":"better_supabase.leases","table":"\"better_supabase\".\"leases\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.lease_charges","table":"\"better_supabase\".\"lease_charges\"","tenant":"tenant_id"},
  {"name":"better_supabase.lease_indexations","table":"\"better_supabase\".\"lease_indexations\"","tenant":"tenant_id"},
  {"name":"better_supabase.lease_parties","table":"\"better_supabase\".\"lease_parties\"","tenant":"tenant_id"},
  {"name":"better_supabase.lease_rent_free_periods","table":"\"better_supabase\".\"lease_rent_free_periods\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_leave()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"leave","level":4,"operations":{"request":"leave.request","read":"leave.read","approve":"leave.approve","manage":"leave.manage"},"tables":[
  {"name":"better_supabase.leave_types","table":"\"better_supabase\".\"leave_types\"","tenant":"tenant_id"},
  {"name":"better_supabase.leave_requests","table":"\"better_supabase\".\"leave_requests\"","user":"user_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_ledger()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"ledger","level":3,"operations":{"read":"ledger.read","manage":"ledger.manage","post":"ledger.post"},"tables":[
  {"name":"better_supabase.ledger_accounts","table":"\"better_supabase\".\"ledger_accounts\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.ledger_transactions","table":"\"better_supabase\".\"ledger_transactions\"","tenant":"tenant_id"},
  {"name":"better_supabase.ledger_entries","table":"\"better_supabase\".\"ledger_entries\"","tenant":"tenant_id"},
  {"name":"better_supabase.ledger_balances","table":"\"better_supabase\".\"ledger_balances\"","tenant":"tenant_id"},
  {"name":"better_supabase.ledger_holds","table":"\"better_supabase\".\"ledger_holds\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_legal_entities()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"legal-entities","level":4,"operations":{"read":"legal_entities.read","manage":"legal_entities.manage"},"tables":[
  {"name":"better_supabase.legal_entities","table":"\"better_supabase\".\"legal_entities\"","tenant":"tenant_id"},
  {"name":"better_supabase.legal_entity_settings","table":"\"better_supabase\".\"legal_entity_settings\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_lims()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"lims","level":4,"operations":{"read":"lims.read","write":"lims.write","manage":"lims.manage"},"tables":[
  {"name":"better_supabase.lims_methods","table":"\"better_supabase\".\"lims_methods\"","tenant":"tenant_id"},
  {"name":"better_supabase.lims_samples","table":"\"better_supabase\".\"lims_samples\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.lims_results","table":"\"better_supabase\".\"lims_results\"","user":"tested_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_mail_sync()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"mail-sync","level":4,"operations":{"read":"mail_sync.read","connect":"mail_sync.connect","send":"mail_sync.send","manage":"mail_sync.manage"},"tables":[
  {"name":"better_supabase.mail_accounts","table":"\"better_supabase\".\"mail_accounts\"","user":"user_id","tenant":"tenant_id","omit":["credential_ref"],"credentials":[{"column":"credential_ref","user":"user_id"}]},
  {"name":"better_supabase.mail_threads","table":"\"better_supabase\".\"mail_threads\"","tenant":"tenant_id"},
  {"name":"better_supabase.mail_messages","table":"\"better_supabase\".\"mail_messages\"","tenant":"tenant_id"},
  {"name":"better_supabase.mail_tracked_links","table":"\"better_supabase\".\"mail_tracked_links\"","tenant":"tenant_id"},
  {"name":"better_supabase.mail_tracking_events","table":"\"better_supabase\".\"mail_tracking_events\"","tenant":"tenant_id"},
  {"name":"better_supabase.mail_thread_subjects","table":"\"better_supabase\".\"mail_thread_subjects\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_maintenance()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"maintenance","level":4,"operations":{"read":"maintenance.read","record":"maintenance.record","manage":"maintenance.manage"},"tables":[
  {"name":"better_supabase.maintenance_plans","table":"\"better_supabase\".\"maintenance_plans\"","tenant":"tenant_id"},
  {"name":"better_supabase.maintenance_plan_parts","table":"\"better_supabase\".\"maintenance_plan_parts\"","tenant":"tenant_id"},
  {"name":"better_supabase.maintenance_meters","table":"\"better_supabase\".\"maintenance_meters\"","tenant":"tenant_id"},
  {"name":"better_supabase.maintenance_meter_readings","table":"\"better_supabase\".\"maintenance_meter_readings\"","user":"read_by","tenant":"tenant_id"},
  {"name":"better_supabase.maintenance_calibrations","table":"\"better_supabase\".\"maintenance_calibrations\"","user":"performed_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_manufacturing()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"manufacturing","level":5,"operations":{"read":"manufacturing.read","write":"manufacturing.write","produce":"manufacturing.produce","manage":"manufacturing.manage"},"tables":[
  {"name":"better_supabase.boms","table":"\"better_supabase\".\"boms\"","tenant":"tenant_id"},
  {"name":"better_supabase.work_centers","table":"\"better_supabase\".\"work_centers\"","tenant":"tenant_id"},
  {"name":"better_supabase.bom_operations","table":"\"better_supabase\".\"bom_operations\"","tenant":"tenant_id"},
  {"name":"better_supabase.bom_components","table":"\"better_supabase\".\"bom_components\"","tenant":"tenant_id"},
  {"name":"better_supabase.production_orders","table":"\"better_supabase\".\"production_orders\"","tenant":"tenant_id"},
  {"name":"better_supabase.production_order_operations","table":"\"better_supabase\".\"production_order_operations\"","tenant":"tenant_id"},
  {"name":"better_supabase.production_consumptions","table":"\"better_supabase\".\"production_consumptions\"","tenant":"tenant_id"},
  {"name":"better_supabase.stock_lot_links","table":"\"better_supabase\".\"stock_lot_links\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_medications()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"medications","level":4,"operations":{"read":"medications.read","prescribe":"medications.prescribe","administer":"medications.administer","manage":"medications.manage"},"tables":[
  {"name":"better_supabase.medications","table":"\"better_supabase\".\"medications\"","tenant":"tenant_id"},
  {"name":"better_supabase.medication_orders","table":"\"better_supabase\".\"medication_orders\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.medication_administrations","table":"\"better_supabase\".\"medication_administrations\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_meetings()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"meetings","level":6,"operations":{"read":"meetings.read","write":"meetings.write","manage":"meetings.manage"},"tables":[
  {"name":"better_supabase.meetings","table":"\"better_supabase\".\"meetings\"","tenant":"tenant_id"},
  {"name":"better_supabase.meeting_attendees","table":"\"better_supabase\".\"meeting_attendees\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.meeting_agenda_items","table":"\"better_supabase\".\"meeting_agenda_items\"","tenant":"tenant_id"},
  {"name":"better_supabase.meeting_decisions","table":"\"better_supabase\".\"meeting_decisions\"","tenant":"tenant_id"},
  {"name":"better_supabase.meeting_action_items","table":"\"better_supabase\".\"meeting_action_items\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_memberships()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"memberships","level":1,"tables":[
  {"name":"public.memberships","table":"\"public\".\"memberships\"","user":"user_id","tenant":"organization_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_memory()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"memory","level":3,"operations":{"read":"memory.read","manage":"memory.manage"},"tables":[
  {"name":"better_supabase.memories","table":"\"better_supabase\".\"memories\"","user":"owner_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.memory_message_embeddings","table":"\"better_supabase\".\"memory_message_embeddings\"","user":"user_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_messaging()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"messaging","level":4,"operations":{"read":"messages.read","send":"messages.send","moderate":"messages.moderate"},"tables":[
  {"name":"better_supabase.conversations","table":"\"better_supabase\".\"conversations\"","user":"created_by","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.conversation_members","table":"\"better_supabase\".\"conversation_members\"","user":"user_id","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.messages","table":"\"better_supabase\".\"messages\"","user":"author_id","tenant":"tenant_id"},
  {"name":"better_supabase.message_edits","table":"\"better_supabase\".\"message_edits\"","user":"edited_by","tenant":"tenant_id"},
  {"name":"better_supabase.thread_reads","table":"\"better_supabase\".\"thread_reads\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.message_record_mentions","table":"\"better_supabase\".\"message_record_mentions\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.thread_summaries","table":"\"better_supabase\".\"thread_summaries\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_metrics()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"metrics","level":3,"operations":{"read":"metrics.read","manage":"metrics.manage"},"tables":[
  {"name":"better_supabase.metric_points","table":"\"better_supabase\".\"metric_points\"","tenant":"tenant_id","export":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_mfa()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"mfa","level":0,"tables":[
  {"name":"better_supabase.sign_in_policies","table":"\"better_supabase\".\"sign_in_policies\"","tenant":"tenant_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_moderation()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"moderation","level":3,"operations":{"read":"moderation.read","report":"moderation.report","manage":"moderation.manage","ban":"moderation.ban"},"tables":[
  {"name":"better_supabase.moderation_items","table":"\"better_supabase\".\"moderation_items\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.moderation_reports","table":"\"better_supabase\".\"moderation_reports\"","user":"reporter_id","tenant":"tenant_id"},
  {"name":"better_supabase.moderation_actions","table":"\"better_supabase\".\"moderation_actions\"","tenant":"tenant_id"},
  {"name":"better_supabase.moderation_bans","table":"\"better_supabase\".\"moderation_bans\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.moderation_statements","table":"\"better_supabase\".\"moderation_statements\"","tenant":"tenant_id"},
  {"name":"better_supabase.moderation_notices","table":"\"better_supabase\".\"moderation_notices\"","user":"notifier_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.moderation_flaggers","table":"\"better_supabase\".\"moderation_flaggers\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.moderation_appeals","table":"\"better_supabase\".\"moderation_appeals\"","user":"appellant_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_notifications()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"notifications","level":1,"operations":{"send":"notifications.send","read":"notifications.read"},"tables":[
  {"name":"better_supabase.notification_events","table":"\"better_supabase\".\"notification_events\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.notification_recipients","table":"\"better_supabase\".\"notification_recipients\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.notification_deliveries","table":"\"better_supabase\".\"notification_deliveries\"","tenant":"tenant_id"},
  {"name":"better_supabase.notification_delivery_events","table":"\"better_supabase\".\"notification_delivery_events\"","tenant":"tenant_id"},
  {"name":"better_supabase.notification_subscriptions","table":"\"better_supabase\".\"notification_subscriptions\"","user":"user_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.notification_preferences","table":"\"better_supabase\".\"notification_preferences\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.notification_digests","table":"\"better_supabase\".\"notification_digests\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.notification_suppressions","table":"\"better_supabase\".\"notification_suppressions\"","user":"user_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_numbering()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"numbering","level":3,"operations":{"read":"numbering.read","assign":"numbering.assign"},"tables":[
  {"name":"better_supabase.number_sequences","table":"\"better_supabase\".\"number_sequences\"","tenant":"tenant_id"},
  {"name":"better_supabase.number_rules","table":"\"better_supabase\".\"number_rules\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_observations()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"observations","level":4,"operations":{"read":"observations.read","record":"observations.record","manage":"observations.manage"},"tables":[
  {"name":"better_supabase.observation_definitions","table":"\"better_supabase\".\"observation_definitions\"","tenant":"tenant_id"},
  {"name":"better_supabase.observations","table":"\"better_supabase\".\"observations\"","user":"performer_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_onboarding()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"onboarding","level":4,"operations":{"read":"onboarding.read","complete":"onboarding.complete"}}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_option_sets()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"option-sets","level":4,"operations":{"read":"option_sets.read","manage":"option_sets.manage"},"tables":[
  {"name":"better_supabase.option_sets","table":"\"better_supabase\".\"option_sets\"","tenant":"tenant_id"},
  {"name":"better_supabase.option_set_items","table":"\"better_supabase\".\"option_set_items\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_orders()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"orders","level":4,"operations":{"manage":"orders.manage","read":"orders.read","prepare":"orders.prepare","overrideCredit":"orders.override_credit"},"tables":[
  {"name":"better_supabase.carts","table":"\"better_supabase\".\"carts\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.cart_lines","table":"\"better_supabase\".\"cart_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_shipping_rates","table":"\"better_supabase\".\"order_shipping_rates\"","tenant":"tenant_id"},
  {"name":"better_supabase.orders","table":"\"better_supabase\".\"orders\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_lines","table":"\"better_supabase\".\"order_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_payments","table":"\"better_supabase\".\"order_payments\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_fulfillments","table":"\"better_supabase\".\"order_fulfillments\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_fulfillment_lines","table":"\"better_supabase\".\"order_fulfillment_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_returns","table":"\"better_supabase\".\"order_returns\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_return_lines","table":"\"better_supabase\".\"order_return_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.order_refunds","table":"\"better_supabase\".\"order_refunds\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_organizations()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"organizations","level":3,"operations":{"update":"organization.update","delete":"organization.delete","listMembers":"members.read","removeMember":"members.remove","suspendMember":"members.remove","updateRole":"members.update_role","transferOwnership":"organization.transfer_ownership"}}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_outbox()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"outbox","level":0,"tables":[
  {"name":"better_supabase.outbox_events","table":"\"better_supabase\".\"outbox_events\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.outbox_consumer_tenants","table":"\"better_supabase\".\"outbox_consumer_tenants\"","tenant":"tenant_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_passes()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"passes","level":3,"operations":{"read":"passes.read","manage":"passes.manage","checkIn":"passes.check_in"},"tables":[
  {"name":"better_supabase.passes","table":"\"better_supabase\".\"passes\"","user":"holder_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.pass_check_ins","table":"\"better_supabase\".\"pass_check_ins\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_payments()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"payments","level":4,"operations":{"read":"payments.read","write":"payments.write","manage":"payments.manage"},"tables":[
  {"name":"better_supabase.payment_accounts","table":"\"better_supabase\".\"payment_accounts\"","tenant":"tenant_id","omit":["credential_ref"],"credentials":[{"column":"credential_ref"}]},
  {"name":"better_supabase.payments","table":"\"better_supabase\".\"payments\"","user":"created_by","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.payment_refunds","table":"\"better_supabase\".\"payment_refunds\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.payment_disputes","table":"\"better_supabase\".\"payment_disputes\"","tenant":"tenant_id"},
  {"name":"better_supabase.payment_payouts","table":"\"better_supabase\".\"payment_payouts\"","tenant":"tenant_id"},
  {"name":"better_supabase.payment_methods","table":"\"better_supabase\".\"payment_methods\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.payment_mandates","table":"\"better_supabase\".\"payment_mandates\"","user":"created_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_payroll_export()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"payroll-export","level":3,"operations":{"read":"payroll_export.read","export":"payroll_export.export"},"tables":[
  {"name":"better_supabase.payroll_runs","table":"\"better_supabase\".\"payroll_runs\"","tenant":"tenant_id"},
  {"name":"better_supabase.payroll_lines","table":"\"better_supabase\".\"payroll_lines\"","user":"user_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_periods()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"periods","level":3,"operations":{"read":"periods.read","write":"periods.write","manage":"periods.manage","postClosing":"periods.post_closing"},"tables":[
  {"name":"better_supabase.periods","table":"\"better_supabase\".\"periods\"","user":"closed_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_permissions()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"permissions","level":2,"operations":{"listRoles":"members.read","setOverride":"roles.manage","explain":"members.read"},"tables":[
  {"name":"better_supabase.permission_overrides","table":"\"better_supabase\".\"permission_overrides\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.platform_roles","table":"\"better_supabase\".\"platform_roles\"","user":"user_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_pipelines()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"pipelines","level":4,"operations":{"read":"pipelines.read","manage":"pipelines.manage"},"tables":[
  {"name":"better_supabase.pipelines","table":"\"better_supabase\".\"pipelines\"","tenant":"tenant_id"},
  {"name":"better_supabase.pipeline_stages","table":"\"better_supabase\".\"pipeline_stages\"","tenant":"tenant_id"},
  {"name":"better_supabase.pipeline_transitions","table":"\"better_supabase\".\"pipeline_transitions\"","tenant":"tenant_id"},
  {"name":"better_supabase.pipeline_stage_history","table":"\"better_supabase\".\"pipeline_stage_history\"","user":"actor_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_posts()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"posts","level":6,"operations":{"read":"posts.read","write":"posts.write","moderate":"posts.moderate","manage":"posts.manage"},"tables":[
  {"name":"better_supabase.post_boards","table":"\"better_supabase\".\"post_boards\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.posts","table":"\"better_supabase\".\"posts\"","user":"author_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_print_formats()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"print-formats","level":5,"operations":{"read":"print_formats.read","manage":"print_formats.manage","print":"print_formats.print"},"tables":[
  {"name":"better_supabase.letterheads","table":"\"better_supabase\".\"letterheads\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.print_formats","table":"\"better_supabase\".\"print_formats\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.printed_documents","table":"\"better_supabase\".\"printed_documents\"","user":"printed_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_profiles()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"profiles","level":0,"tables":[
  {"name":"better_supabase.profiles","table":"\"better_supabase\".\"profiles\"","user":"id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_project_budgets()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"project-budgets","level":6,"operations":{"read":"project_budgets.read","manage":"project_budgets.manage"},"tables":[
  {"name":"better_supabase.project_budgets","table":"\"better_supabase\".\"project_budgets\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.project_billing_methods","table":"\"better_supabase\".\"project_billing_methods\"","tenant":"tenant_id"},
  {"name":"better_supabase.project_phase_fees","table":"\"better_supabase\".\"project_phase_fees\"","tenant":"tenant_id"},
  {"name":"better_supabase.project_change_orders","table":"\"better_supabase\".\"project_change_orders\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.project_budget_lines","table":"\"better_supabase\".\"project_budget_lines\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_promotions()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"promotions","level":5,"operations":{"manage":"promotions.manage","read":"promotions.read"},"tables":[
  {"name":"better_supabase.promotions","table":"\"better_supabase\".\"promotions\"","tenant":"tenant_id"},
  {"name":"better_supabase.promotion_codes","table":"\"better_supabase\".\"promotion_codes\"","tenant":"tenant_id"},
  {"name":"better_supabase.cart_promotion_codes","table":"\"better_supabase\".\"cart_promotion_codes\"","tenant":"tenant_id"},
  {"name":"better_supabase.promotion_redemptions","table":"\"better_supabase\".\"promotion_redemptions\"","tenant":"tenant_id"},
  {"name":"better_supabase.document_discounts","table":"\"better_supabase\".\"document_discounts\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_prompts()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"prompts","level":0,"tables":[
  {"name":"better_supabase.prompt_versions","table":"\"better_supabase\".\"prompt_versions\"","tenant":"tenant_id"},
  {"name":"better_supabase.prompt_labels","table":"\"better_supabase\".\"prompt_labels\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_public_holidays()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"public-holidays","level":3,"operations":{"read":"public_holidays.read","manage":"public_holidays.manage"},"tables":[
  {"name":"better_supabase.holiday_calendars","table":"\"better_supabase\".\"holiday_calendars\"","tenant":"tenant_id"},
  {"name":"better_supabase.public_holidays","table":"\"better_supabase\".\"public_holidays\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_push()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"push","level":0,"tables":[
  {"name":"better_supabase.push_devices","table":"\"better_supabase\".\"push_devices\"","user":"user_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_qualifications()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"qualifications","level":4,"operations":{"read":"qualifications.read","grant":"qualifications.grant","manage":"qualifications.manage"},"tables":[
  {"name":"better_supabase.qualification_types","table":"\"better_supabase\".\"qualification_types\"","tenant":"tenant_id"},
  {"name":"better_supabase.qualification_requirements","table":"\"better_supabase\".\"qualification_requirements\"","tenant":"tenant_id"},
  {"name":"better_supabase.qualifications","table":"\"better_supabase\".\"qualifications\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_quotes()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"quotes","level":4,"operations":{"read":"quotes.read","write":"quotes.write","manage":"quotes.manage"},"tables":[
  {"name":"better_supabase.quote_alternative_sets","table":"\"better_supabase\".\"quote_alternative_sets\"","tenant":"tenant_id"},
  {"name":"better_supabase.quote_alternatives","table":"\"better_supabase\".\"quote_alternatives\"","tenant":"tenant_id"},
  {"name":"better_supabase.quote_line_groups","table":"\"better_supabase\".\"quote_line_groups\"","tenant":"tenant_id"},
  {"name":"better_supabase.quote_line_terms","table":"\"better_supabase\".\"quote_line_terms\"","tenant":"tenant_id"},
  {"name":"better_supabase.quotes","table":"\"better_supabase\".\"quotes\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.quote_lines","table":"\"better_supabase\".\"quote_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.quote_versions","table":"\"better_supabase\".\"quote_versions\"","tenant":"tenant_id"},
  {"name":"better_supabase.quote_version_lines","table":"\"better_supabase\".\"quote_version_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.quote_tax_lines","table":"\"better_supabase\".\"quote_tax_lines\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_reactions()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"reactions","level":3,"operations":{"read":"reactions.read","create":"reactions.create","manage":"reactions.manage"},"tables":[
  {"name":"better_supabase.reactions","table":"\"better_supabase\".\"reactions\"","user":"user_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.reaction_scores","table":"\"better_supabase\".\"reaction_scores\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.custom_emoji","table":"\"better_supabase\".\"custom_emoji\"","user":"created_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_record_shares()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"record-shares","level":3,"tables":[
  {"name":"better_supabase.record_shares","table":"\"better_supabase\".\"record_shares\"","user":"user_id","tenant":"tenant_id","restore":false,"record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_referrals()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"referrals","level":4,"operations":{"read":"referrals.read","write":"referrals.write","manage":"referrals.manage"},"tables":[
  {"name":"better_supabase.referral_codes","table":"\"better_supabase\".\"referral_codes\"","user":"referrer_id","tenant":"tenant_id"},
  {"name":"better_supabase.referrals","table":"\"better_supabase\".\"referrals\"","user":"referrer_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_relations()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"relations","level":3,"operations":{"read":"relations.read","manage":"relations.manage"},"tables":[
  {"name":"better_supabase.relations","table":"\"better_supabase\".\"relations\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_reminders()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"reminders","level":3,"operations":{"manage":"reminders.manage","read":"reminders.read"},"tables":[
  {"name":"better_supabase.recurrence_rules","table":"\"better_supabase\".\"recurrence_rules\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.reminders","table":"\"better_supabase\".\"reminders\"","user":"user_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_rentals()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"rentals","level":4,"operations":{"read":"rentals.read","manage":"rentals.manage"},"tables":[
  {"name":"better_supabase.rental_rates","table":"\"better_supabase\".\"rental_rates\"","tenant":"tenant_id"},
  {"name":"better_supabase.rentals","table":"\"better_supabase\".\"rentals\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.rental_lines","table":"\"better_supabase\".\"rental_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.rental_periods","table":"\"better_supabase\".\"rental_periods\"","tenant":"tenant_id"},
  {"name":"better_supabase.rental_extras","table":"\"better_supabase\".\"rental_extras\"","tenant":"tenant_id"},
  {"name":"better_supabase.rental_handovers","table":"\"better_supabase\".\"rental_handovers\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_reports()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"reports","level":3,"operations":{"read":"reports.read","write":"reports.write","manage":"reports.manage","export":"reports.export"},"tables":[
  {"name":"better_supabase.reports","table":"\"better_supabase\".\"reports\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.report_dashboards","table":"\"better_supabase\".\"report_dashboards\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.report_panels","table":"\"better_supabase\".\"report_panels\"","tenant":"tenant_id"},
  {"name":"better_supabase.report_exports","table":"\"better_supabase\".\"report_exports\"","user":"requested_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_reviews()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"reviews","level":4,"operations":{"manage":"reviews.manage"},"tables":[
  {"name":"better_supabase.reviews","table":"\"better_supabase\".\"reviews\"","user":"author_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.review_stats","table":"\"better_supabase\".\"review_stats\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_rfqs()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"rfqs","level":4,"operations":{"read":"rfqs.read","write":"rfqs.write","manage":"rfqs.manage"},"tables":[
  {"name":"better_supabase.rfqs","table":"\"better_supabase\".\"rfqs\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.rfq_lines","table":"\"better_supabase\".\"rfq_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.rfq_suppliers","table":"\"better_supabase\".\"rfq_suppliers\"","tenant":"tenant_id"},
  {"name":"better_supabase.rfq_quotes","table":"\"better_supabase\".\"rfq_quotes\"","user":"submitted_by","tenant":"tenant_id"},
  {"name":"better_supabase.rfq_quote_lines","table":"\"better_supabase\".\"rfq_quote_lines\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_risks()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"risks","level":4,"operations":{"read":"risks.read","write":"risks.write","assess":"risks.assess","manage":"risks.manage"},"tables":[
  {"name":"better_supabase.risk_matrices","table":"\"better_supabase\".\"risk_matrices\"","tenant":"tenant_id"},
  {"name":"better_supabase.risks","table":"\"better_supabase\".\"risks\"","tenant":"tenant_id"},
  {"name":"better_supabase.risk_assessments","table":"\"better_supabase\".\"risk_assessments\"","user":"assessed_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_row_scopes()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"row-scopes","level":4,"operations":{"manage":"row_scopes.manage"},"tables":[
  {"name":"better_supabase.row_scopes","table":"\"better_supabase\".\"row_scopes\"","user":"user_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_saved_views()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"saved-views","level":3,"operations":{"read":"saved_views.read","share":"saved_views.share","publish":"saved_views.publish"},"tables":[
  {"name":"better_supabase.shared_views","table":"\"better_supabase\".\"shared_views\"","tenant":"tenant_id"},
  {"name":"better_supabase.saved_view_preferences","table":"\"better_supabase\".\"saved_view_preferences\"","user":"user_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_scores()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"scores","level":4,"operations":{"read":"scores.read","manage":"scores.manage","compute":"scores.compute"},"tables":[
  {"name":"better_supabase.score_models","table":"\"better_supabase\".\"score_models\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.score_model_versions","table":"\"better_supabase\".\"score_model_versions\"","user":"saved_by","tenant":"tenant_id"},
  {"name":"better_supabase.scores","table":"\"better_supabase\".\"scores\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_search()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"search","level":4,"operations":{"read":"search.read"},"tables":[
  {"name":"better_supabase.search_documents","table":"\"better_supabase\".\"search_documents\"","tenant":"tenant_id","export":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_segments()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"segments","level":4,"operations":{"read":"segments.read","write":"segments.write"},"tables":[
  {"name":"better_supabase.segments","table":"\"better_supabase\".\"segments\"","tenant":"tenant_id"},
  {"name":"better_supabase.segment_members","table":"\"better_supabase\".\"segment_members\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_sequences()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"sequences","level":4,"operations":{"read":"sequences.read","enroll":"sequences.enroll","manage":"sequences.manage"},"tables":[
  {"name":"better_supabase.sequences","table":"\"better_supabase\".\"sequences\"","user":"created_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_service_accounts()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"service-accounts","level":3,"operations":{"read":"service_accounts.read","manage":"service_accounts.manage"},"tables":[
  {"name":"better_supabase.service_principals","table":"\"better_supabase\".\"service_principals\"","tenant":"tenant_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_settings()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"settings","level":3,"operations":{"read":"settings.read","update":"settings.update","platform":"settings.manage"},"tables":[
  {"name":"better_supabase.user_settings","table":"\"better_supabase\".\"user_settings\"","user":"user_id"},
  {"name":"better_supabase.organization_settings","table":"\"better_supabase\".\"organization_settings\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_share_links()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"share-links","level":3,"operations":{"create":"share_links.create","read":"share_links.read"},"tables":[
  {"name":"better_supabase.share_links","table":"\"better_supabase\".\"share_links\"","user":"created_by","tenant":"tenant_id","restore":false,"omit":["token_hash","password_hash"],"record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_shifts()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"shifts","level":4,"operations":{"read":"shifts.read","write":"shifts.write","request":"shifts.request","manage":"shifts.manage"},"tables":[
  {"name":"better_supabase.shift_templates","table":"\"better_supabase\".\"shift_templates\"","tenant":"tenant_id"},
  {"name":"better_supabase.shifts","table":"\"better_supabase\".\"shifts\"","tenant":"tenant_id"},
  {"name":"better_supabase.shift_assignments","table":"\"better_supabase\".\"shift_assignments\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.shift_swaps","table":"\"better_supabase\".\"shift_swaps\"","user":"from_id","tenant":"tenant_id"},
  {"name":"better_supabase.shift_availability","table":"\"better_supabase\".\"shift_availability\"","user":"user_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_shipments()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"shipments","level":3,"operations":{"read":"shipments.read","manage":"shipments.manage"},"tables":[
  {"name":"better_supabase.shipments","table":"\"better_supabase\".\"shipments\"","user":"created_by","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.shipment_packages","table":"\"better_supabase\".\"shipment_packages\"","tenant":"tenant_id"},
  {"name":"better_supabase.shipment_tracking_events","table":"\"better_supabase\".\"shipment_tracking_events\"","tenant":"tenant_id"},
  {"name":"better_supabase.shipment_lines","table":"\"better_supabase\".\"shipment_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.intrastat_lines","table":"\"better_supabase\".\"intrastat_lines\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_sick_leave()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"sick-leave","level":3,"operations":{"read":"sick_leave.read","report":"sick_leave.report","manage":"sick_leave.manage"},"tables":[
  {"name":"better_supabase.sick_leave_cases","table":"\"better_supabase\".\"sick_leave_cases\"","user":"reported_by","tenant":"tenant_id"},
  {"name":"better_supabase.sick_leave_updates","table":"\"better_supabase\".\"sick_leave_updates\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_signatures()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"signatures","level":4,"operations":{"read":"signatures.read","request":"signatures.request","manage":"signatures.manage"},"tables":[
  {"name":"better_supabase.signature_requests","table":"\"better_supabase\".\"signature_requests\"","user":"requested_by","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.signatures","table":"\"better_supabase\".\"signatures\"","user":"signer","tenant":"tenant_id"},
  {"name":"better_supabase.signature_proofs","table":"\"better_supabase\".\"signature_proofs\"","user":"signer","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_sla()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"sla","level":4,"operations":{"read":"sla.read","manage":"sla.manage"},"tables":[
  {"name":"better_supabase.sla_policies","table":"\"better_supabase\".\"sla_policies\"","tenant":"tenant_id"},
  {"name":"better_supabase.sla_calendars","table":"\"better_supabase\".\"sla_calendars\"","tenant":"tenant_id"},
  {"name":"better_supabase.sla_escalations","table":"\"better_supabase\".\"sla_escalations\"","tenant":"tenant_id"},
  {"name":"better_supabase.sla_clocks","table":"\"better_supabase\".\"sla_clocks\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_sso()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"sso","level":3,"operations":{"manage":"sso.manage"},"tables":[
  {"name":"better_supabase.sso_domains","table":"\"better_supabase\".\"sso_domains\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.sso_providers","table":"\"better_supabase\".\"sso_providers\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.scim_users","table":"\"better_supabase\".\"scim_users\"","user":"user_id","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.scim_groups","table":"\"better_supabase\".\"scim_groups\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.scim_group_roles","table":"\"better_supabase\".\"scim_group_roles\"","tenant":"tenant_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_state_machine()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"state-machine","level":3,"tables":[
  {"name":"better_supabase.status_history","table":"\"better_supabase\".\"status_history\"","user":"actor_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.status_stages","table":"\"better_supabase\".\"status_stages\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.subject_lifecycles","table":"\"better_supabase\".\"subject_lifecycles\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.status_action_requests","table":"\"better_supabase\".\"status_action_requests\"","tenant":"tenant_id","export":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_stored_value()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"stored-value","level":4,"operations":{"read":"stored_value.read","manage":"stored_value.manage","redeem":"stored_value.redeem"},"tables":[
  {"name":"better_supabase.value_wallets","table":"\"better_supabase\".\"value_wallets\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.value_lots","table":"\"better_supabase\".\"value_lots\"","tenant":"tenant_id"},
  {"name":"better_supabase.value_movements","table":"\"better_supabase\".\"value_movements\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_streams()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"streams","level":0,"tables":[
  {"name":"better_supabase.streams","table":"\"better_supabase\".\"streams\"","user":"owner_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_subjects()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"subjects","level":3,"operations":{"manage":"subjects.manage"},"tables":[
  {"name":"better_supabase.subject_members","table":"\"better_supabase\".\"subject_members\"","user":"user_id","tenant":"tenant_id","restore":false,"record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_subscriptions()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"subscriptions","level":5,"operations":{"read":"subscriptions.read","manage":"subscriptions.manage","collect":"subscriptions.collect"},"tables":[
  {"name":"better_supabase.subscription_plans","table":"\"better_supabase\".\"subscription_plans\"","tenant":"tenant_id"},
  {"name":"better_supabase.subscription_plan_prices","table":"\"better_supabase\".\"subscription_plan_prices\"","tenant":"tenant_id"},
  {"name":"better_supabase.subscriptions","table":"\"better_supabase\".\"subscriptions\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.subscription_lines","table":"\"better_supabase\".\"subscription_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.subscription_periods","table":"\"better_supabase\".\"subscription_periods\"","tenant":"tenant_id"},
  {"name":"better_supabase.subscription_events","table":"\"better_supabase\".\"subscription_events\"","tenant":"tenant_id"},
  {"name":"better_supabase.subscription_changes","table":"\"better_supabase\".\"subscription_changes\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_sync()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"sync","level":3,"operations":{"read":"sync.read","request":"sync.request","manage":"sync.manage"},"tables":[
  {"name":"better_supabase.sync_connections","table":"\"better_supabase\".\"sync_connections\"","tenant":"tenant_id","omit":["credential_ref"],"credentials":[{"column":"credential_ref"}]},
  {"name":"better_supabase.sync_id_maps","table":"\"better_supabase\".\"sync_id_maps\"","tenant":"tenant_id"},
  {"name":"better_supabase.sync_states","table":"\"better_supabase\".\"sync_states\"","tenant":"tenant_id","omit":["claim"]},
  {"name":"better_supabase.sync_connection_cursors","table":"\"better_supabase\".\"sync_connection_cursors\"","tenant":"tenant_id"},
  {"name":"better_supabase.sync_connection_webhook_keys","table":"\"better_supabase\".\"sync_connection_webhook_keys\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_tags()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"tags","level":3,"operations":{"manage":"tags.manage","read":"tags.read","apply":"tags.apply"},"tables":[
  {"name":"better_supabase.tags","table":"\"better_supabase\".\"tags\"","tenant":"tenant_id"},
  {"name":"better_supabase.taggings","table":"\"better_supabase\".\"taggings\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_tasks()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"tasks","level":5,"operations":{"read":"tasks.read","write":"tasks.write","manage":"tasks.manage","share":"tasks.share"},"tables":[
  {"name":"better_supabase.work_items","table":"\"better_supabase\".\"work_items\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.work_item_claims","table":"\"better_supabase\".\"work_item_claims\"","user":"holder_id","tenant":"tenant_id","export":false},
  {"name":"better_supabase.work_item_specification_lines","table":"\"better_supabase\".\"work_item_specification_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.work_item_blockers","table":"\"better_supabase\".\"work_item_blockers\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.work_item_holds","table":"\"better_supabase\".\"work_item_holds\"","tenant":"tenant_id"},
  {"name":"better_supabase.work_item_material_lines","table":"\"better_supabase\".\"work_item_material_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.work_item_checklist_items","table":"\"better_supabase\".\"work_item_checklist_items\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.work_item_assignees","table":"\"better_supabase\".\"work_item_assignees\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.work_projects","table":"\"better_supabase\".\"work_projects\"","tenant":"tenant_id"},
  {"name":"better_supabase.iterations","table":"\"better_supabase\".\"iterations\"","tenant":"tenant_id"},
  {"name":"better_supabase.milestones","table":"\"better_supabase\".\"milestones\"","tenant":"tenant_id"},
  {"name":"better_supabase.iteration_cadences","table":"\"better_supabase\".\"iteration_cadences\"","tenant":"tenant_id"},
  {"name":"better_supabase.iteration_snapshots","table":"\"better_supabase\".\"iteration_snapshots\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_tax()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"tax","level":3,"operations":{"read":"tax.read","manage":"tax.manage"},"tables":[
  {"name":"better_supabase.tax_codes","table":"\"better_supabase\".\"tax_codes\"","tenant":"tenant_id"},
  {"name":"better_supabase.tax_rates","table":"\"better_supabase\".\"tax_rates\"","tenant":"tenant_id"},
  {"name":"better_supabase.invoice_tax_lines","table":"\"better_supabase\".\"invoice_tax_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.tax_returns","table":"\"better_supabase\".\"tax_returns\"","tenant":"tenant_id"},
  {"name":"better_supabase.eu_sales_list_lines","table":"\"better_supabase\".\"eu_sales_list_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.tax_vat_filings","table":"\"better_supabase\".\"tax_vat_filings\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_teams()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"teams","level":3,"operations":{"manage":"teams.manage","read":"teams.read"},"tables":[
  {"name":"better_supabase.teams","table":"\"better_supabase\".\"teams\"","user":"created_by","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.team_members","table":"\"better_supabase\".\"team_members\"","user":"user_id","tenant":"tenant_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_telephony()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"telephony","level":4,"operations":{"read":"telephony.read","write":"telephony.write","manage":"telephony.manage"},"tables":[
  {"name":"better_supabase.calls","table":"\"better_supabase\".\"calls\"","user":"user_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.phone_numbers","table":"\"better_supabase\".\"phone_numbers\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_templates()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"templates","level":3,"operations":{"read":"templates.read","apply":"templates.apply","manage":"templates.manage"},"tables":[
  {"name":"better_supabase.templates","table":"\"better_supabase\".\"templates\"","tenant":"tenant_id"},
  {"name":"better_supabase.template_applications","table":"\"better_supabase\".\"template_applications\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.template_schedules","table":"\"better_supabase\".\"template_schedules\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.template_schedule_runs","table":"\"better_supabase\".\"template_schedule_runs\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_tills()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"tills","level":4,"operations":{"read":"tills.read","write":"tills.write","manage":"tills.manage"},"tables":[
  {"name":"better_supabase.tills","table":"\"better_supabase\".\"tills\"","tenant":"tenant_id"},
  {"name":"better_supabase.till_sessions","table":"\"better_supabase\".\"till_sessions\"","user":"opened_by","tenant":"tenant_id"},
  {"name":"better_supabase.till_movements","table":"\"better_supabase\".\"till_movements\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.till_counts","table":"\"better_supabase\".\"till_counts\"","user":"counted_by","tenant":"tenant_id"},
  {"name":"better_supabase.till_deposits","table":"\"better_supabase\".\"till_deposits\"","user":"created_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_time_entries()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"time-entries","level":4,"operations":{"read":"time_entries.read","track":"time_entries.track","approve":"time_entries.approve","manage":"time_entries.manage"},"tables":[
  {"name":"better_supabase.time_entries","table":"\"better_supabase\".\"time_entries\"","user":"user_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.timesheets","table":"\"better_supabase\".\"timesheets\"","user":"user_id","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_time_rules()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"time-rules","level":5,"operations":{"read":"time_rules.read","manage":"time_rules.manage","run":"time_rules.run"},"tables":[
  {"name":"better_supabase.time_rule_profiles","table":"\"better_supabase\".\"time_rule_profiles\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.time_rules","table":"\"better_supabase\".\"time_rules\"","tenant":"tenant_id"},
  {"name":"better_supabase.time_rule_runs","table":"\"better_supabase\".\"time_rule_runs\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.time_rule_lines","table":"\"better_supabase\".\"time_rule_lines\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_timeline()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"timeline","level":3,"operations":{"read":"timeline.read"},"tables":[
  {"name":"better_supabase.timeline_entries","table":"\"better_supabase\".\"timeline_entries\"","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_trash()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"trash","level":3,"operations":{"read":"trash.read","create":"trash.create","restore":"trash.restore","manage":"trash.manage"},"tables":[
  {"name":"better_supabase.trash_items","table":"\"better_supabase\".\"trash_items\"","user":"trashed_by","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_usage()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"usage","level":3,"operations":{"read":"usage.read","record":"usage.record"},"tables":[
  {"name":"better_supabase.usage_counters","table":"\"better_supabase\".\"usage_counters\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.usage_events","table":"\"better_supabase\".\"usage_events\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.usage_history","table":"\"better_supabase\".\"usage_history\"","user":"actor_id","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.usage_distinct","table":"\"better_supabase\".\"usage_distinct\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.usage_billed_periods","table":"\"better_supabase\".\"usage_billed_periods\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.usage_quotas","table":"\"better_supabase\".\"usage_quotas\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.usage_leases","table":"\"better_supabase\".\"usage_leases\"","user":"actor_id","tenant":"tenant_id","restore":false}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_versions()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"versions","level":3,"operations":{"read":"versions.read","create":"versions.create","restore":"versions.restore","manage":"versions.manage"},"tables":[
  {"name":"better_supabase.versions","table":"\"better_supabase\".\"versions\"","user":"created_by","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_waitlist()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"waitlist","level":3,"operations":{"manage":"waitlist.manage","invite":"waitlist.invite"},"tables":[
  {"name":"better_supabase.waitlist_entries","table":"\"better_supabase\".\"waitlist_entries\"","user":"user_id"},
  {"name":"better_supabase.invite_codes","table":"\"better_supabase\".\"invite_codes\"","tenant":"tenant_id"},
  {"name":"better_supabase.invite_code_redemptions","table":"\"better_supabase\".\"invite_code_redemptions\"","user":"user_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_warehouse()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"warehouse","level":5,"operations":{"read":"warehouse.read","pick":"warehouse.pick","manage":"warehouse.manage"},"tables":[
  {"name":"better_supabase.pick_waves","table":"\"better_supabase\".\"pick_waves\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.pick_lists","table":"\"better_supabase\".\"pick_lists\"","user":"assignee_id","tenant":"tenant_id"},
  {"name":"better_supabase.pick_lines","table":"\"better_supabase\".\"pick_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.count_plans","table":"\"better_supabase\".\"count_plans\"","tenant":"tenant_id"},
  {"name":"better_supabase.putaway_rules","table":"\"better_supabase\".\"putaway_rules\"","tenant":"tenant_id"},
  {"name":"better_supabase.bin_slots","table":"\"better_supabase\".\"bin_slots\"","tenant":"tenant_id"},
  {"name":"better_supabase.tyre_sets","table":"\"better_supabase\".\"tyre_sets\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.variant_sizes","table":"\"better_supabase\".\"variant_sizes\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_warranty()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"warranty","level":4,"operations":{"read":"warranty.read","write":"warranty.write","decide":"warranty.decide"},"tables":[
  {"name":"better_supabase.warranty_claims","table":"\"better_supabase\".\"warranty_claims\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.warranty_claim_lines","table":"\"better_supabase\".\"warranty_claim_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.warranty_claim_feedback","table":"\"better_supabase\".\"warranty_claim_feedback\"","user":"recorded_by","tenant":"tenant_id"},
  {"name":"better_supabase.warranty_claim_credits","table":"\"better_supabase\".\"warranty_claim_credits\"","user":"created_by","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_webhooks()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"webhooks","level":1,"operations":{"manage":"webhooks.manage","read":"webhooks.read"},"tables":[
  {"name":"better_supabase.webhook_endpoints","table":"\"better_supabase\".\"webhook_endpoints\"","tenant":"tenant_id","omit":["credential_ref"],"credentials":[{"column":"credential_ref"}]},
  {"name":"better_supabase.webhook_endpoint_secrets","table":"\"better_supabase\".\"webhook_endpoint_secrets\"","tenant":"tenant_id","export":false,"restore":false},
  {"name":"better_supabase.webhook_deliveries","table":"\"better_supabase\".\"webhook_deliveries\"","tenant":"tenant_id"}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_workflow_editor()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"workflow-editor","level":4,"operations":{"read":"workflow_editor.read","run":"workflow_editor.run","write":"workflow_editor.write","publish":"workflow_editor.publish","manage":"workflow_editor.manage"},"tables":[
  {"name":"better_supabase.workflow_definitions","table":"\"better_supabase\".\"workflow_definitions\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.workflow_opt_outs","table":"\"better_supabase\".\"workflow_opt_outs\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.workflow_definition_grants","table":"\"better_supabase\".\"workflow_definition_grants\"","user":"created_by"},
  {"name":"better_supabase.workflow_credentials","table":"\"better_supabase\".\"workflow_credentials\"","tenant":"tenant_id","restore":false,"omit":["credential_ref"],"credentials":[{"column":"credential_ref"}]}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifest_workflows()
  RETURNS jsonb
  LANGUAGE sql
  IMMUTABLE
  SET search_path TO ''
  AS $function$
  select '{"block":"workflows","level":3,"operations":{"read":"workflows.read","run":"workflows.run","manage":"workflows.manage"},"tables":[
  {"name":"better_supabase.workflow_runs","table":"\"better_supabase\".\"workflow_runs\"","user":"actor_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.workflow_schedules","table":"\"better_supabase\".\"workflow_schedules\"","user":"created_by","tenant":"tenant_id"},
  {"name":"better_supabase.workflow_start_requests","table":"\"better_supabase\".\"workflow_start_requests\"","user":"actor_id","tenant":"tenant_id","record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}}
]}'::jsonb
$function$;

CREATE OR REPLACE FUNCTION better_supabase.block_manifests()
  RETURNS TABLE (
    block    text,
    manifest jsonb
  )
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_fn record;
  v_manifest jsonb;
  v_manifests jsonb[] := '{}';
begin
  for v_fn in
    select p.proname as name, p.proowner = (select o.proowner from pg_catalog.pg_proc o where o.oid = to_regprocedure('better_supabase.block_manifests()')) as own
    from pg_catalog.pg_proc p
    where p.pronamespace = 'better_supabase'::regnamespace
      and p.proname like 'block\_manifest\_%'
      and p.pronargs = 0
  loop
    -- Leaving one out would leave its tables out of an export or the purge.
    if not v_fn.own then
      raise exception 'better_supabase.% has another owner than block_manifests', v_fn.name
        using errcode = '42501', hint = 'LIFECYCLE_MANIFEST_OWNER';
    end if;
    execute pg_catalog.format('select better_supabase.%I()', v_fn.name) into v_manifest;
    -- An array grows in place; one jsonb document is copied on every append.
    v_manifests := v_manifests || v_manifest;
  end loop;
  return query
    select s.value ->> 'block', s.value
    from unnest(v_manifests) as s(value)
    order by (s.value ->> 'level')::integer, s.value ->> 'block';
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.data_lifecycle_credentials()
  RETURNS TABLE (
    name     text,
    tbl      text,
    col      text,
    user_col text
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select t.value ->> 'name', t.value ->> 'table', c.value ->> 'column', c.value ->> 'user'
  from better_supabase.block_manifests() s,
    jsonb_array_elements(s.manifest -> 'tables') t,
    jsonb_array_elements(t.value -> 'credentials') c
$function$;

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
  select m.* from (
    select k.subject, t.value ->> 'name', t.value ->> 'table', t.value ->> k.key,
      coalesce((t.value ->> 'purge')::boolean, true),
      array(select jsonb_array_elements_text(t.value -> 'omit')),
      coalesce((t.value ->> 'export')::boolean, true)
    from (values (1, 'user', 'user'), (2, 'organization', 'tenant')) as k(n, subject, key)
    cross join better_supabase.block_manifests() with ordinality as s(block, manifest, n)
    cross join lateral jsonb_array_elements(s.manifest -> 'tables') with ordinality as t(value, n)
    where t.value ? k.key
    order by k.n, s.n, t.n
  ) as m(subject, name, tbl, col, purge, omit, exported)
  ) as t(subject, name, tbl, col, purge, omit, exported)
$function$;

CREATE OR REPLACE FUNCTION better_supabase.data_restore_tables()
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
begin
  return (
  with listed as (
    select t.name, t.tbl, t.col, t.omit, to_regclass(t.tbl) as oid
    from "better_supabase"."data_lifecycle_tables"() t
    where t.subject = 'organization' and t.exported and to_regclass(t.tbl) is not null
      and t.name not in (
        select b.value ->> 'name'
        from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') b
        where b.value ->> 'restore' = 'false'
      )
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'name', l.name,
    'tenantColumn', l.col,
    'columns', (
      select coalesce(jsonb_agg(a.attname order by a.attnum), '[]'::jsonb)
      from pg_catalog.pg_attribute a
      where a.attrelid = l.oid and a.attnum > 0 and not a.attisdropped
        and a.attgenerated = '' and a.attidentity <> 'a'
        and a.attname <> all (coalesce(l.omit, '{}'))
    ),
    'keyColumns', (
      select coalesce(jsonb_agg(a.attname order by k.ord), '[]'::jsonb)
      from pg_catalog.pg_constraint c
      cross join lateral unnest(c.conkey) with ordinality as k(attnum, ord)
      join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
      where c.conrelid = l.oid and c.contype = 'p' and a.attname <> l.col
    ),
    'references', (
      select coalesce(jsonb_agg(distinct o.name), '[]'::jsonb)
      from pg_catalog.pg_constraint c
      join listed o on o.oid = c.confrelid
      where c.conrelid = l.oid and c.contype = 'f' and c.confrelid <> c.conrelid
    )
  ) order by l.name), '[]'::jsonb)
  from listed l
  );
end
$function$;

CREATE OR REPLACE FUNCTION better_supabase.operation_permission (
  op text
)
  RETURNS text
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_name text;
  v_key text;
begin
  v_name := 'block_manifest_' || replace(split_part(op, '.', 1), '-', '_');
  if not exists (
    select 1 from pg_catalog.pg_proc p
    where p.pronamespace = 'better_supabase'::regnamespace and p.proname = v_name and p.pronargs = 0
      and p.proowner = (select o.proowner from pg_catalog.pg_proc o where o.oid = to_regprocedure('better_supabase.operation_permission(text)'))
  ) then
    return null;
  end if;
  execute pg_catalog.format('select better_supabase.%I() -> ''operations'' ->> $1', v_name)
    into v_key using substr(op, strpos(op, '.') + 1);
  return v_key;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.organization_credential_refs (
  tenant uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_entry record;
  v_type text;
  v_refs jsonb;
  v_all jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges organizations' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."organization_deletions" x
    where x."tenant_id" = organization_credential_refs.tenant and x."cancelled_at" is null
      and x."purged_at" is null and x."purge_at" <= now()
  ) then
    raise exception 'No due deletion for this organization' using errcode = 'P0002', hint = 'ORGANIZATION_DELETION_NOT_DUE';
  end if;
  if exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."tenant_id" is null or x."tenant_id" = organization_credential_refs.tenant)
  ) then
    raise exception 'A legal hold covers this organization, so it can''t be purged' using errcode = 'P0001', hint = 'ORGANIZATION_LEGAL_HOLD';
  end if;
  for v_entry in
    select c.name, c.tbl, c.col, c.user_col, t.col as tenant_col
    from "better_supabase"."data_lifecycle_credentials"() c
    join "better_supabase"."data_lifecycle_tables"() t on t.subject = 'organization' and t.name = c.name and t.purge
    -- A text column (payment_accounts) holds the name of a credential, not a ref.
    join pg_catalog.pg_attribute r on r.attrelid = to_regclass(c.tbl) and r.attname = c.col
      and r.atttypid = 'pg_catalog.jsonb'::regtype and not r.attisdropped
    order by c.name, c.col
  loop
    select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
    from pg_catalog.pg_attribute a
    where a.attrelid = to_regclass(v_entry.tbl) and a.attname = v_entry.tenant_col and not a.attisdropped;
    execute format(
      'select coalesce(jsonb_agg(jsonb_build_object(''table'', $2, ''column'', $3, ''ref'', r.ref, ''user_id'', r.user_id, ''in_tenant'', not (jsonb_typeof(r.ref -> ''tenant'') is distinct from ''string'' or (r.ref ->> ''tenant'') is distinct from ($1)::text))), ''[]''::jsonb)
       from (select t.%I as ref, %s as user_id from %s t where t.%I = $1::%s) r
       where jsonb_typeof(r.ref) = ''object''',
      v_entry.col,
      case when v_entry.user_col is null then 'null::text' else format('t.%I::text', v_entry.user_col) end,
      v_entry.tbl, v_entry.tenant_col, v_type
    ) into v_refs
    using organization_credential_refs.tenant::text, v_entry.name, v_entry.col;
    v_all := v_all || v_refs;
  end loop;
  return v_all;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.purge_organization (
  tenant uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."organization_deletions";
  v_table record;
  v_type text;
  v_count bigint;
  v_deleted jsonb := '{}'::jsonb;
  v_pending text[];
  v_tables jsonb;
  v_left text[];
  v_name text;
  v_pass integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges organizations' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."organization_deletions" x
  where x."tenant_id" = purge_organization.tenant and x."cancelled_at" is null and x."purged_at" is null
  for update;
  if v_row."tenant_id" is null or v_row."purge_at" > now() then
    raise exception 'No due deletion for this organization' using errcode = 'P0002', hint = 'ORGANIZATION_DELETION_NOT_DUE';
  end if;
  if exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."tenant_id" is null or x."tenant_id" = purge_organization.tenant)
  ) then
    raise exception 'A legal hold covers this organization, so it can''t be purged' using errcode = 'P0001', hint = 'ORGANIZATION_LEGAL_HOLD';
  end if;
  -- Held fiscal rows move to the archive before anything is deleted.
  perform "better_supabase"."archive_fiscal_rows"(purge_organization.tenant::text);
  declare
    v_hook regprocedure := to_regprocedure('"public"."on_organization_purge"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using purge_organization.tenant;
    end if;
  end;
  -- Tables go in reverse order; a table whose rows another table still
  -- references (a restricting foreign key) waits for a later pass.
  select coalesce(array_agg(t.name order by t.n desc), '{}'),
    coalesce(jsonb_object_agg(t.name, jsonb_build_object('tbl', t.tbl, 'col', t.col) order by t.n desc), '{}'::jsonb)
  into v_pending, v_tables
  from "better_supabase"."data_lifecycle_tables"() with ordinality as t(subject, name, tbl, col, purge, omit, exported, n)
  where t.subject = 'organization' and t.purge and to_regclass(t.tbl) is not null
      and to_regclass(t.tbl) <> to_regclass('"better_supabase"."organization_deletions"') and to_regclass(t.tbl) is distinct from to_regclass('"public"."organizations"');
  perform set_config('better_supabase.purge_tenant', purge_organization.tenant::text, true);
  for v_pass in 1..10 loop
    exit when cardinality(v_pending) = 0;
    v_left := '{}';
    foreach v_name in array v_pending loop
      select x.tbl, x.col into v_table from jsonb_to_record(v_tables -> v_name) as x(tbl text, col text);
      select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
      from pg_catalog.pg_attribute a
      where a.attrelid = to_regclass(v_table.tbl) and a.attname = v_table.col and not a.attisdropped;
      begin
        execute format('delete from %s t where t.%I = $1::%s', v_table.tbl, v_table.col, v_type)
          using purge_organization.tenant::text;
        get diagnostics v_count = row_count;
        v_deleted := v_deleted || jsonb_build_object(v_name, coalesce((v_deleted ->> v_name)::bigint, 0) + v_count);
      exception when foreign_key_violation or restrict_violation or check_violation then
        -- Another table's rows still point here (or a set null action breaks
        -- a check on them): try again after the other tables.
        v_left := v_left || v_name;
      end;
    end loop;
    if v_left = v_pending then
      raise exception 'Rows in % still have references the purge does not delete', array_to_string(v_left, ', ')
        using errcode = '23503', hint = 'ORGANIZATION_PURGE_BLOCKED';
    end if;
    v_pending := v_left;
  end loop;
  perform set_config('better_supabase.purge_tenant', '', true);
  update "better_supabase"."organization_deletions" x set "purged_at" = now() where x."tenant_id" = v_row."tenant_id" returning * into v_row;
  begin
    delete from "public"."organizations" where "id" = purge_organization.tenant;
  exception when foreign_key_violation or restrict_violation then
    raise exception 'Rows still reference the organization: %', sqlerrm
      using errcode = '23503', hint = 'ORGANIZATION_PURGE_BLOCKED';
  end;
  perform "better_supabase".emit_event('organization.purged', jsonb_build_object('organizationId', v_row."tenant_id"::text, 'userId', null::uuid, 'purgeAfter', v_row."purge_at"), 'organizations/' || v_row."tenant_id"::text, (null)::text, 'organization.purged:' || v_row."tenant_id"::text, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'organization.purged',
    category => 'data',
    target_type => 'organization',
    record_id => v_row."tenant_id"::text,
    tenant => (null)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id"::text, 'userId', null::uuid, 'purgeAfter', v_row."purge_at"),
    idempotency_key => 'organization.purged:' || v_row."tenant_id"::text
  );
  return jsonb_build_object('organizationId', v_row."tenant_id"::text, 'deleted', v_deleted);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.request_subject_export (
  subject_type text,
  subject_id   text,
  format       text DEFAULT 'ndjson'::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."data_exports";
  v_tenant uuid;
  v_record jsonb;
  v_name text;
  v_reveal text;
  v_reveal_schema text;
  v_proc text;
  v_arg text;
  v_sealed text[];
  v_plain jsonb;
  v_entry record;
  v_rows jsonb;
  v_fields jsonb;
  v_parts jsonb := '{}'::jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'Sign in to export data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  if request_subject_export.format is null or request_subject_export.format not in ('ndjson', 'csv') then
    raise exception 'format must be ndjson or csv' using errcode = '22023', hint = 'DATA_EXPORT_FORMAT';
  end if;
  case request_subject_export.subject_type
    when 'message' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."messages" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.messages';
      v_reveal := 'messages_reveal';
      v_reveal_schema := 'better_supabase';
    when 'conversation' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."conversations" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.conversations';
      v_reveal := 'conversations_reveal';
      v_reveal_schema := 'better_supabase';
    when 'channel' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."channels" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.channels';
      v_reveal := 'channels_reveal';
      v_reveal_schema := 'better_supabase';
    when 'company' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."companies" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.companies';
      v_reveal := 'companies_reveal';
      v_reveal_schema := 'better_supabase';
    when 'person' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."people" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.people';
      v_reveal := 'people_reveal';
      v_reveal_schema := 'better_supabase';
    when 'deal' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."deals" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.deals';
      v_reveal := 'deals_reveal';
      v_reveal_schema := 'better_supabase';
    when 'course' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."courses" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.courses';
      v_reveal := 'courses_reveal';
      v_reveal_schema := 'better_supabase';
    when 'post' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."posts" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.posts';
      v_reveal := 'posts_reveal';
      v_reveal_schema := 'better_supabase';
    when 'activity' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."activities" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.activities';
      v_reveal := 'activities_reveal';
      v_reveal_schema := 'better_supabase';
    when 'quote' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."quotes" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.quotes';
      v_reveal := 'quotes_reveal';
      v_reveal_schema := 'better_supabase';
    when 'work_item' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."work_items" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.work_items';
      v_reveal := 'work_items_reveal';
      v_reveal_schema := 'better_supabase';
    when 'work_project' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."work_projects" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.work_projects';
      v_reveal := 'work_projects_reveal';
      v_reveal_schema := 'better_supabase';
    when 'employee' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."employees" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.employees';
      v_reveal := 'employees_reveal';
      v_reveal_schema := 'better_supabase';
    when 'ledger_account' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."ledger_accounts" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.ledger_accounts';
      v_reveal := 'ledger_accounts_reveal';
      v_reveal_schema := 'better_supabase';
    when 'invoice' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."invoices" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.invoices';
      v_reveal := 'invoices_reveal';
      v_reveal_schema := 'better_supabase';
    when 'product' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."products" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.products';
      v_reveal := 'products_reveal';
      v_reveal_schema := 'better_supabase';
    when 'product_variant' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."product_variants" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.product_variants';
      v_reveal := 'product_variants_reveal';
      v_reveal_schema := 'better_supabase';
    when 'rfq' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."rfqs" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.rfqs';
      v_reveal := 'rfqs_reveal';
      v_reveal_schema := 'better_supabase';
    when 'till' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."tills" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.tills';
      v_reveal := 'tills_reveal';
      v_reveal_schema := 'better_supabase';
    when 'order' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."orders" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.orders';
      v_reveal := 'orders_reveal';
      v_reveal_schema := 'better_supabase';
    when 'calendar_event' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."calendar_events" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.calendar_events';
      v_reveal := 'calendar_events_reveal';
      v_reveal_schema := 'better_supabase';
    when 'booking' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."bookings" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.bookings';
      v_reveal := 'bookings_reveal';
      v_reveal_schema := 'better_supabase';
    when 'asset' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."assets" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.assets';
      v_reveal := 'assets_reveal';
      v_reveal_schema := 'better_supabase';
    when 'asset_location' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."asset_locations" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.asset_locations';
      v_reveal := 'asset_locations_reveal';
      v_reveal_schema := 'better_supabase';
    when 'lease' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."leases" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.leases';
      v_reveal := 'leases_reveal';
      v_reveal_schema := 'better_supabase';
    when 'rental' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."rentals" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.rentals';
      v_reveal := 'rentals_reveal';
      v_reveal_schema := 'better_supabase';
    when 'financing_agreement' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."financing_agreements" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.financing_agreements';
      v_reveal := 'financing_agreements_reveal';
      v_reveal_schema := 'better_supabase';
    when 'subscription' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."subscriptions" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.subscriptions';
      v_reveal := 'subscriptions_reveal';
      v_reveal_schema := 'better_supabase';
    when 'value_wallet' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."value_wallets" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.value_wallets';
      v_reveal := 'value_wallets_reveal';
      v_reveal_schema := 'better_supabase';
    when 'custom_object_record' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."custom_object_records" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.custom_object_records';
      v_reveal := 'custom_object_records_reveal';
      v_reveal_schema := 'better_supabase';
    when 'expense_report' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."expense_reports" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.expense_reports';
      v_reveal := 'expense_reports_reveal';
      v_reveal_schema := 'better_supabase';
    when 'expense_line' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."expense_lines" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.expense_lines';
      v_reveal := 'expense_lines_reveal';
      v_reveal_schema := 'better_supabase';
    when 'donation_fund' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."donation_funds" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.donation_funds';
      v_reveal := 'donation_funds_reveal';
      v_reveal_schema := 'better_supabase';
    when 'warranty_claim' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."warranty_claims" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.warranty_claims';
      v_reveal := 'warranty_claims_reveal';
      v_reveal_schema := 'better_supabase';
    when 'work_order' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."work_orders" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.work_orders';
      v_reveal := 'work_orders_reveal';
      v_reveal_schema := 'better_supabase';
    when 'shipment' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."shipments" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.shipments';
      v_reveal := 'shipments_reveal';
      v_reveal_schema := 'better_supabase';
    when 'contract' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."contracts" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.contracts';
      v_reveal := 'contracts_reveal';
      v_reveal_schema := 'better_supabase';
    when 'control' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."controls" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.controls';
      v_reveal := 'controls_reveal';
      v_reveal_schema := 'better_supabase';
    when 'compliance_policy' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."compliance_policies" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.compliance_policies';
      v_reveal := 'compliance_policies_reveal';
      v_reveal_schema := 'better_supabase';
    when 'qualification_type' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."qualification_types" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.qualification_types';
      v_reveal := 'qualification_types_reveal';
      v_reveal_schema := 'better_supabase';
    when 'risk' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."risks" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.risks';
      v_reveal := 'risks_reveal';
      v_reveal_schema := 'better_supabase';
    when 'case' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."cases" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.cases';
      v_reveal := 'cases_reveal';
      v_reveal_schema := 'better_supabase';
    when 'inspection' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."inspections" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.inspections';
      v_reveal := 'inspections_reveal';
      v_reveal_schema := 'better_supabase';
    when 'inspection_program' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."inspection_programs" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.inspection_programs';
      v_reveal := 'inspection_programs_reveal';
      v_reveal_schema := 'better_supabase';
    when 'inspection_finding' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."inspection_findings" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.inspection_findings';
      v_reveal := 'inspection_findings_reveal';
      v_reveal_schema := 'better_supabase';
    when 'form' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."forms" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.forms';
      v_reveal := 'forms_reveal';
      v_reveal_schema := 'better_supabase';
    when 'meeting' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."meetings" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.meetings';
      v_reveal := 'meetings_reveal';
      v_reveal_schema := 'better_supabase';
    when 'meeting_decision' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."meeting_decisions" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.meeting_decisions';
      v_reveal := 'meeting_decisions_reveal';
      v_reveal_schema := 'better_supabase';
    when 'maintenance_plan' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."maintenance_plans" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.maintenance_plans';
      v_reveal := 'maintenance_plans_reveal';
      v_reveal_schema := 'better_supabase';
    when 'dam_usage_right' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."dam_usage_rights" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.dam_usage_rights';
      v_reveal := 'dam_usage_rights_reveal';
      v_reveal_schema := 'better_supabase';
    when 'lims_sample' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."lims_samples" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.lims_samples';
      v_reveal := 'lims_samples_reveal';
      v_reveal_schema := 'better_supabase';
    when 'tax_code' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."tax_codes" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.tax_codes';
      v_reveal := 'tax_codes_reveal';
      v_reveal_schema := 'better_supabase';
    when 'production_order' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."production_orders" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.production_orders';
      v_reveal := 'production_orders_reveal';
      v_reveal_schema := 'better_supabase';
    when 'work_center' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."work_centers" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.work_centers';
      v_reveal := 'work_centers_reveal';
      v_reveal_schema := 'better_supabase';
    when 'bank_account' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."bank_accounts" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.bank_accounts';
      v_reveal := 'bank_accounts_reveal';
      v_reveal_schema := 'better_supabase';
    when 'care_plan' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."care_plans" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.care_plans';
      v_reveal := 'care_plans_reveal';
      v_reveal_schema := 'better_supabase';
    when 'incident' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."incidents" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.incidents';
      v_reveal := 'incidents_reveal';
      v_reveal_schema := 'better_supabase';
    when 'advisory' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."advisories" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.advisories';
      v_reveal := 'advisories_reveal';
      v_reveal_schema := 'better_supabase';
    when 'advisory_product' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."advisory_products" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.advisory_products';
      v_reveal := 'advisory_products_reveal';
      v_reveal_schema := 'better_supabase';
    when 'vulnerability' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."vulnerabilities" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.vulnerabilities';
      v_reveal := 'vulnerabilities_reveal';
      v_reveal_schema := 'better_supabase';
    when 'content_entry' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."content_entries" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.content_entries';
      v_reveal := 'content_entries_reveal';
      v_reveal_schema := 'better_supabase';
    when 'document' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."documents" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.documents';
      v_reveal := 'documents_reveal';
      v_reveal_schema := 'better_supabase';
    when 'customer' then
      select to_jsonb(s.*), s."organization_id" into v_record, v_tenant
      from "public"."customers" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'public.customers';
      v_reveal := 'customers_reveal';
      v_reveal_schema := 'public';
    when 'drive_node' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."drive_nodes" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.drive_nodes';
      v_reveal := 'drive_nodes_reveal';
      v_reveal_schema := 'better_supabase';
    when 'organization' then
      select to_jsonb(s.*), s."id" into v_record, v_tenant
      from "public"."organizations" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'public.organizations';
      v_reveal := 'organizations_reveal';
      v_reveal_schema := 'public';
    when 'application' then
      select to_jsonb(s.*), s."tenant_id" into v_record, v_tenant
      from "better_supabase"."applications" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'better_supabase.applications';
      v_reveal := 'applications_reveal';
      v_reveal_schema := 'better_supabase';
    when 'change_request' then
      select to_jsonb(s.*), s."organization_id" into v_record, v_tenant
      from "public"."change_requests" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'public.change_requests';
      v_reveal := 'change_requests_reveal';
      v_reveal_schema := 'public';
    when 'project' then
      select to_jsonb(s.*), s."organization_id" into v_record, v_tenant
      from "public"."projects" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'public.projects';
      v_reveal := 'projects_reveal';
      v_reveal_schema := 'public';
    when 'task' then
      select to_jsonb(s.*), s."organization_id" into v_record, v_tenant
      from "public"."tasks" s where s."id" = (request_subject_export.subject_id)::uuid;
      v_name := 'public.tasks';
      v_reveal := 'tasks_reveal';
      v_reveal_schema := 'public';
    else
      raise exception 'subject_type is not a record type in config.recordTypes' using errcode = '22023', hint = 'DATA_EXPORT_SUBJECT';
  end case;
  if v_record is null or not (((v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'data_lifecycle.export'), false))) and (case request_subject_export.subject_type
      when 'channel' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'company' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'person' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'deal' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'course' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'post' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'activity' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'quote' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'work_item' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'work_project' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'employee' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'ledger_account' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'invoice' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'product' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'product_variant' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'rfq' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'till' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'order' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'calendar_event' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'booking' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'asset' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'asset_location' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'lease' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'rental' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'financing_agreement' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'subscription' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'value_wallet' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'custom_object_record' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'expense_report' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'expense_line' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'donation_fund' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'warranty_claim' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'work_order' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'shipment' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'contract' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'control' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'compliance_policy' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'qualification_type' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'risk' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'case' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'inspection' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'inspection_program' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'inspection_finding' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'form' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'meeting' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'meeting_decision' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'maintenance_plan' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'dam_usage_right' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'lims_sample' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'tax_code' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'production_order' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'work_center' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'bank_account' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'care_plan' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'incident' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'advisory' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'advisory_product' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'vulnerability' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'content_entry' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'document' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'customer' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'drive_node' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'application' then coalesce("better_supabase"."can_subject"(request_subject_export.subject_type, request_subject_export.subject_id, 'read'), false)
      when 'message' then exists (select 1 from "better_supabase"."messages" m where m."id" = (request_subject_export.subject_id)::uuid and coalesce("better_supabase"."can_conversation"(m."conversation_id", 'read'), false))
      when 'conversation' then coalesce("better_supabase"."can_conversation"((request_subject_export.subject_id)::uuid, 'read'), false)
      else true
    end)) then
    raise exception 'You may not export this record' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."data_exports" x
  where x."subject" = 'record' and x."subject_type" = request_subject_export.subject_type
    and x."subject_id" = request_subject_export.subject_id and x."requested_by" = auth.uid()
    and x."status" in ('pending', 'running');
  if v_row."id" is not null then
    return to_jsonb(v_row);
  end if;
  -- Only the owner's reveal function, so one another role created never runs
  -- with this function's rights.
  select pg_catalog.format('%I.%I', n.nspname, p.proname), pg_catalog.format_type(p.proargtypes[0], null),
    array(select a.name from unnest(p.proargnames, p.proargmodes::text[]) with ordinality a(name, mode, n)
      where a.mode = 't' order by a.n offset 1)
  into v_proc, v_arg, v_sealed
  from pg_catalog.pg_proc p
  join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = v_reveal_schema and p.proname = v_reveal and p.pronargs = 1
    and p.proowner = (select r.oid from pg_catalog.pg_roles r where r.rolname = current_user)
  limit 1;
  -- The stored ciphertext never leaves: a caller the reveal returns no row
  -- for gets the record without its encrypted columns.
  if v_proc is not null then
    execute format('select to_jsonb(r.*) from %s(array[$1]::%s) r', v_proc, v_arg) into v_plain
    using request_subject_export.subject_id;
    v_record := (v_record - coalesce(v_sealed, '{}'::text[])) || coalesce(v_plain, '{}'::jsonb);
  end if;
  v_record := v_record
    - array(select o from "better_supabase"."data_lifecycle_tables"() t, unnest(t.omit) o where t.name = v_name)
    - array(select jsonb_array_elements_text(t.value -> 'omit')
        from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') t
        where t.value ->> 'name' = v_name)
    - array(select k from jsonb_object_keys(v_record) k where k ~* 'token|secret|_hash|password|api_key|license_key');
  v_parts := jsonb_build_object(v_name, jsonb_build_array(v_record));
  for v_entry in
    select t.value ->> 'name' as name, t.value ->> 'table' as tbl, t.value -> 'record' as rec,
      array(select jsonb_array_elements_text(t.value -> 'omit')) as omit
    from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') t
    where t.value ? 'record' and to_regclass(t.value ->> 'table') is not null
      and t.value ->> 'name' <> 'better_supabase.field_values'
  loop
    execute pg_catalog.format(
      'select coalesce(jsonb_agg((to_jsonb(t.*) - $1) order by t.ctid), ''[]''::jsonb) from %s t where t.%I::text = $2 and t.%I::text = $3%s',
      v_entry.tbl, v_entry.rec ->> 'type', v_entry.rec ->> 'id',
      case when v_entry.rec ? 'tenant' then pg_catalog.format(' and ($4 is null or t.%I::text = $4)', v_entry.rec ->> 'tenant') else '' end
    ) into v_rows
    using v_entry.omit, request_subject_export.subject_type, request_subject_export.subject_id, v_tenant::text;
    if jsonb_array_length(v_rows) > 0 then
      v_parts := v_parts || jsonb_build_object(v_entry.name, v_rows);
    end if;
  end loop;
  if v_tenant is not null then
    v_fields := coalesce("better_supabase"."get_field_values"(v_tenant, request_subject_export.subject_type, request_subject_export.subject_id), '[]'::jsonb);
    select coalesce(jsonb_agg(((to_jsonb(t.*)) || jsonb_build_object('value_text', f.value ->> 'text')) order by t.ctid), '[]'::jsonb) into v_rows
    from "better_supabase"."field_values" t
    join jsonb_array_elements(v_fields) f on f.value ->> 'id' = t."id"::text
    where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and t."tenant_id"::text = v_tenant::text;
    if jsonb_array_length(v_rows) > 0 then
      v_parts := v_parts || jsonb_build_object('better_supabase.field_values', v_rows);
    end if;
  end if;
  insert into "better_supabase"."data_exports" ("subject", "tenant_id", "subject_type", "subject_id", "format")
  values ('record', v_tenant, request_subject_export.subject_type, request_subject_export.subject_id, request_subject_export.format)
  returning * into v_row;
  insert into "better_supabase"."data_export_contents" ("export_id", "parts") values (v_row."id", v_parts);
  perform "better_supabase".emit_event('data_export.requested', jsonb_build_object('exportId', v_row."id", 'subject', v_row."subject", 'organizationId', v_row."tenant_id"::text, 'userId', v_row."user_id", 'requestedBy', v_row."requested_by", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id"), 'data-exports/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'data_export.requested',
    category => 'data',
    target_type => 'data_export',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('exportId', v_row."id", 'subject', v_row."subject", 'organizationId', v_row."tenant_id"::text, 'userId', v_row."user_id", 'requestedBy', v_row."requested_by", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id")
  );
  return to_jsonb(v_row);
end;
$function$;

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_access_requests"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_access_requests"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_accounting"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_accounting"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_acknowledgements"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_acknowledgements"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_activities"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_activities"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_advisories"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_advisories"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_agent_checkout"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_agent_checkout"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_agents"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_agents"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_ai_cache"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_ai_cache"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_ai_chat"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_ai_chat"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_ai_evals"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_ai_evals"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_ai_files"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_ai_files"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_ai_guardrails"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_ai_guardrails"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_ai_keys"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_ai_keys"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_ai_schedules"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_ai_schedules"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_announcements"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_announcements"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_api_keys"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_api_keys"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_appraisals"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_appraisals"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_approvals"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_approvals"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_assets"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_assets"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_assignment"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_assignment"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_attachments"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_attachments"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_attendance"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_attendance"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_audit"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_audit"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_automations"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_automations"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_banking"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_banking"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_billable_time"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_billable_time"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_billing"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_billing"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_bookings"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_bookings"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_bulk_actions"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_bulk_actions"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_calendar"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_calendar"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_campaigns"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_campaigns"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_care_plans"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_care_plans"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_cases"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_cases"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_catalog"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_catalog"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_channels"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_channels"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_chat_sdk_state"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_chat_sdk_state"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_clinical_decision_support"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_clinical_decision_support"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_collections"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_collections"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_comments"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_comments"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_commissions"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_commissions"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_compliance"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_compliance"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_connections"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_connections"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_connectors"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_connectors"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_consents"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_consents"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_contacts"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_contacts"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_content"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_content"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_contracts"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_contracts"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_courses"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_courses"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_credits"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_credits"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_custom_fields"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_custom_fields"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_custom_objects"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_custom_objects"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_dam"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_dam"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_data_lifecycle"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_data_lifecycle"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_deadlines"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_deadlines"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_deals"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_deals"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_dispatch"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_dispatch"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_document_lifecycle"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_document_lifecycle"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_document_links"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_document_links"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_document_templates"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_document_templates"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_documents"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_documents"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_domains"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_domains"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_donations"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_donations"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_drive"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_drive"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_duplicates"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_duplicates"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_e_prescribing"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_e_prescribing"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_employees"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_employees"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_enrichment"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_enrichment"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_enrollments"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_enrollments"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_expenses"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_expenses"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_field_encryption"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_field_encryption"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_field_history"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_field_history"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_financing"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_financing"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_flags"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_flags"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_forecasts"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_forecasts"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_forms"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_forms"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_funding"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_funding"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_goals"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_goals"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_guests"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_guests"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_hiring"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_hiring"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_identities"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_identities"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_impersonation"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_impersonation"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_imports"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_imports"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_inbox"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_inbox"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_incidents"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_incidents"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_incoming_webhooks"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_incoming_webhooks"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_inspections"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_inspections"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_inventory"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_inventory"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_invitations"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_invitations"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_invoices"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_invoices"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_knowledge"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_knowledge"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_lead_scoring"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_lead_scoring"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_leases"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_leases"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_leave"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_leave"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_ledger"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_ledger"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_legal_entities"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_legal_entities"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_lims"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_lims"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_mail_sync"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_mail_sync"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_maintenance"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_maintenance"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_manufacturing"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_manufacturing"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_medications"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_medications"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_meetings"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_meetings"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_memberships"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_memberships"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_memory"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_memory"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_messaging"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_messaging"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_metrics"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_metrics"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_mfa"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_mfa"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_moderation"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_moderation"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_notifications"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_notifications"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_numbering"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_numbering"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_observations"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_observations"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_onboarding"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_onboarding"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_option_sets"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_option_sets"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_orders"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_orders"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_organizations"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_organizations"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_outbox"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_outbox"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_passes"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_passes"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_payments"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_payments"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_payroll_export"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_payroll_export"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_periods"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_periods"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_permissions"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_permissions"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_pipelines"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_pipelines"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_posts"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_posts"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_print_formats"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_print_formats"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_profiles"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_profiles"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_project_budgets"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_project_budgets"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_promotions"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_promotions"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_prompts"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_prompts"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_public_holidays"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_public_holidays"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_push"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_push"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_qualifications"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_qualifications"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_quotes"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_quotes"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_reactions"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_reactions"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_record_shares"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_record_shares"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_referrals"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_referrals"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_relations"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_relations"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_reminders"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_reminders"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_rentals"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_rentals"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_reports"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_reports"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_reviews"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_reviews"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_rfqs"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_rfqs"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_risks"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_risks"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_row_scopes"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_row_scopes"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_saved_views"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_saved_views"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_scores"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_scores"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_search"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_search"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_segments"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_segments"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_sequences"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_sequences"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_service_accounts"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_service_accounts"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_settings"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_settings"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_share_links"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_share_links"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_shifts"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_shifts"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_shipments"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_shipments"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_sick_leave"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_sick_leave"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_signatures"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_signatures"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_sla"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_sla"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_sso"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_sso"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_state_machine"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_state_machine"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_stored_value"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_stored_value"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_streams"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_streams"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_subjects"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_subjects"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_subscriptions"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_subscriptions"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_sync"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_sync"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_tags"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_tags"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_tasks"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_tasks"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_tax"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_tax"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_teams"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_teams"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_telephony"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_telephony"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_templates"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_templates"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_tills"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_tills"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_time_entries"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_time_entries"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_time_rules"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_time_rules"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_timeline"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_timeline"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_trash"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_trash"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_usage"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_usage"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_versions"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_versions"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_waitlist"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_waitlist"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_warehouse"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_warehouse"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_warranty"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_warranty"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_webhooks"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_webhooks"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_workflow_editor"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_workflow_editor"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifest_workflows"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifest_workflows"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."block_manifests"() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."block_manifests"() TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."operation_permission"(text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."operation_permission"(text) TO "anon", "authenticated", "service_role";
