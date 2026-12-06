-- squawk-ignore-file ban-concurrent-index-creation-in-transaction
-- The Supabase CLI sends this file without a transaction block, so each
-- concurrent build runs on its own (.squawk.toml assumes one per file).
-- Built concurrently so writes keep going while each index builds, with a
-- lock_timeout so no build waits behind a long query.
set lock_timeout = '5s';

CREATE INDEX CONCURRENTLY IF NOT EXISTS accounting_budget_lines_tenant_idx ON better_supabase.accounting_budget_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS accounting_dimension_values_tenant_idx ON better_supabase.accounting_dimension_values USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS activity_subjects_tenant_idx ON better_supabase.activity_subjects USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS agent_installs_tenant_idx ON better_supabase.agent_installs USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS ai_projects_tenant_idx ON better_supabase.ai_projects USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS ai_task_runs_tenant_idx ON better_supabase.ai_task_runs USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS application_scorecards_tenant_idx ON better_supabase.application_scorecards USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS approval_decisions_tenant_idx ON better_supabase.approval_decisions USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS asset_assignments_tenant_idx ON better_supabase.asset_assignments USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS assignment_queue_members_tenant_idx ON better_supabase.assignment_queue_members USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS attachment_versions_tenant_idx ON better_supabase.attachment_versions USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS booking_availability_tenant_idx ON better_supabase.booking_availability USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS booking_exceptions_tenant_idx ON better_supabase.booking_exceptions USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS calendar_attendees_tenant_idx ON better_supabase.calendar_attendees USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS calendar_event_alarms_tenant_idx ON better_supabase.calendar_event_alarms USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS calendar_events_tenant_idx ON better_supabase.calendar_events USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS cart_lines_tenant_idx ON better_supabase.cart_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS cart_promotion_codes_tenant_idx ON better_supabase.cart_promotion_codes USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS catalog_channel_products_tenant_idx ON better_supabase.catalog_channel_products USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS collection_favorites_tenant_idx ON better_supabase.collection_favorites USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS collection_products_tenant_idx ON better_supabase.collection_products USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS comment_tasks_tenant_idx ON better_supabase.comment_tasks USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS company_people_tenant_idx ON better_supabase.company_people USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS connector_grants_tenant_idx ON better_supabase.connector_grants USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS conversation_members_tenant_idx ON better_supabase.conversation_members USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS course_certificates_tenant_idx ON better_supabase.course_certificates USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS course_lesson_progress_tenant_idx ON better_supabase.course_lesson_progress USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS course_lessons_tenant_idx ON better_supabase.course_lessons USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS course_modules_tenant_idx ON better_supabase.course_modules USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS deal_contacts_tenant_idx ON better_supabase.deal_contacts USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS deal_lines_tenant_idx ON better_supabase.deal_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS deal_members_tenant_idx ON better_supabase.deal_members USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS dispatch_route_stops_tenant_idx ON better_supabase.dispatch_route_stops USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS employee_contracts_tenant_idx ON better_supabase.employee_contracts USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS employee_private_details_tenant_idx ON better_supabase.employee_private_details USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS eu_sales_list_lines_tenant_idx ON better_supabase.eu_sales_list_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS field_values_tenant_idx ON better_supabase.field_values USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS form_versions_tenant_idx ON better_supabase.form_versions USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS inbox_conversation_events_tenant_idx ON better_supabase.inbox_conversation_events USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS inbox_drafts_tenant_idx ON better_supabase.inbox_drafts USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS inbox_message_deliveries_tenant_idx ON better_supabase.inbox_message_deliveries USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS inbox_message_details_tenant_idx ON better_supabase.inbox_message_details USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS interviews_tenant_idx ON better_supabase.interviews USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS inventory_receipt_lines_tenant_idx ON better_supabase.inventory_receipt_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS inventory_receipts_tenant_idx ON better_supabase.inventory_receipts USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS invoice_charges_tenant_idx ON better_supabase.invoice_charges USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS invoice_dunning_history_tenant_idx ON better_supabase.invoice_dunning_history USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS invoice_dunning_run_items_tenant_idx ON better_supabase.invoice_dunning_run_items USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS invoice_lines_tenant_idx ON better_supabase.invoice_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS ledger_holds_tenant_idx ON better_supabase.ledger_holds USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS lims_results_tenant_idx ON better_supabase.lims_results USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS mail_thread_subjects_tenant_idx ON better_supabase.mail_thread_subjects USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS mail_tracked_links_tenant_idx ON better_supabase.mail_tracked_links USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS mail_tracking_events_tenant_idx ON better_supabase.mail_tracking_events USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS maintenance_request_assignees_tenant_idx ON better_supabase.maintenance_request_assignees USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS maintenance_request_checklist_items_tenant_idx ON better_supabase.maintenance_request_checklist_items USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS maintenance_request_material_lines_tenant_idx ON better_supabase.maintenance_request_material_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS maintenance_request_specification_lines_tenant_idx ON better_supabase.maintenance_request_specification_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS memory_message_embeddings_tenant_idx ON better_supabase.memory_message_embeddings USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS message_edits_tenant_idx ON better_supabase.message_edits USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS message_record_mentions_tenant_idx ON better_supabase.message_record_mentions USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS messages_tenant_idx ON better_supabase.messages USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS moderation_actions_tenant_idx ON better_supabase.moderation_actions USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS moderation_reports_tenant_idx ON better_supabase.moderation_reports USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS notification_deliveries_tenant_idx ON better_supabase.notification_deliveries USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS notification_delivery_events_tenant_idx ON better_supabase.notification_delivery_events USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS notification_events_tenant_idx ON better_supabase.notification_events USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS notification_preferences_tenant_idx ON better_supabase.notification_preferences USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS notification_recipients_tenant_idx ON better_supabase.notification_recipients USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS option_set_items_tenant_idx ON better_supabase.option_set_items USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS order_fulfillment_lines_tenant_idx ON better_supabase.order_fulfillment_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS order_fulfillments_tenant_idx ON better_supabase.order_fulfillments USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS order_kitchen_routes_tenant_idx ON better_supabase.order_kitchen_routes USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS order_lines_tenant_idx ON better_supabase.order_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS order_payments_tenant_idx ON better_supabase.order_payments USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS order_refunds_tenant_idx ON better_supabase.order_refunds USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS order_return_lines_tenant_idx ON better_supabase.order_return_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS order_returns_tenant_idx ON better_supabase.order_returns USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS pipeline_stage_history_tenant_idx ON better_supabase.pipeline_stage_history USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS pipeline_stages_tenant_idx ON better_supabase.pipeline_stages USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS pipeline_transitions_tenant_idx ON better_supabase.pipeline_transitions USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS product_categories_tenant_idx ON better_supabase.product_categories USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS product_media_tenant_idx ON better_supabase.product_media USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS product_option_values_tenant_idx ON better_supabase.product_option_values USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS product_options_tenant_idx ON better_supabase.product_options USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS product_prices_tenant_idx ON better_supabase.product_prices USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS product_relations_tenant_idx ON better_supabase.product_relations USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS product_translations_tenant_idx ON better_supabase.product_translations USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS product_variant_translations_tenant_idx ON better_supabase.product_variant_translations USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS product_variant_values_tenant_idx ON better_supabase.product_variant_values USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS promotion_redemptions_tenant_idx ON better_supabase.promotion_redemptions USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS purchase_order_lines_tenant_idx ON better_supabase.purchase_order_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS purchase_order_tax_lines_tenant_idx ON better_supabase.purchase_order_tax_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS purchase_requisition_lines_tenant_idx ON better_supabase.purchase_requisition_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS quote_lines_tenant_idx ON better_supabase.quote_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS quote_tax_lines_tenant_idx ON better_supabase.quote_tax_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS quote_versions_tenant_idx ON better_supabase.quote_versions USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS rfq_lines_tenant_idx ON better_supabase.rfq_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS rfq_quote_lines_tenant_idx ON better_supabase.rfq_quote_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS rfq_quotes_tenant_idx ON better_supabase.rfq_quotes USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS rfq_suppliers_tenant_idx ON better_supabase.rfq_suppliers USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS saved_items_tenant_idx ON better_supabase.saved_items USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS saved_view_preferences_tenant_idx ON better_supabase.saved_view_preferences USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS scheduled_inbox_messages_tenant_idx ON better_supabase.scheduled_inbox_messages USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS score_model_versions_tenant_idx ON better_supabase.score_model_versions USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS shipment_lines_tenant_idx ON better_supabase.shipment_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS shipment_packages_tenant_idx ON better_supabase.shipment_packages USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS shipment_tracking_events_tenant_idx ON better_supabase.shipment_tracking_events USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS signatures_tenant_idx ON better_supabase.signatures USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS sla_clocks_tenant_idx ON better_supabase.sla_clocks USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS sla_escalations_tenant_idx ON better_supabase.sla_escalations USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS status_history_tenant_idx ON better_supabase.status_history USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS status_stages_tenant_idx ON better_supabase.status_stages USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS stock_count_lines_tenant_idx ON better_supabase.stock_count_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS stock_reservations_tenant_idx ON better_supabase.stock_reservations USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS stock_transfer_lines_tenant_idx ON better_supabase.stock_transfer_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS stock_transfers_tenant_idx ON better_supabase.stock_transfers USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS subject_collection_entries_tenant_idx ON better_supabase.subject_collection_entries USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS subject_members_tenant_idx ON better_supabase.subject_members USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS support_requests_tenant_idx ON better_supabase.support_requests USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS support_sessions_tenant_idx ON better_supabase.support_sessions USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS tax_rates_tenant_idx ON better_supabase.tax_rates USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS thread_reads_tenant_idx ON better_supabase.thread_reads USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS thread_summaries_tenant_idx ON better_supabase.thread_summaries USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS till_counts_tenant_idx ON better_supabase.till_counts USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS till_deposits_tenant_idx ON better_supabase.till_deposits USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS till_movements_tenant_idx ON better_supabase.till_movements USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS work_item_assignees_tenant_idx ON better_supabase.work_item_assignees USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS work_item_checklist_items_tenant_idx ON better_supabase.work_item_checklist_items USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS work_item_material_lines_tenant_idx ON better_supabase.work_item_material_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS work_item_specification_lines_tenant_idx ON better_supabase.work_item_specification_lines USING btree (tenant_id);

CREATE INDEX CONCURRENTLY IF NOT EXISTS work_order_parts_tenant_idx ON better_supabase.work_order_parts USING btree (tenant_id);
