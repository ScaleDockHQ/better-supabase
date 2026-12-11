-- Validates the task material line checks the previous migration added NOT
-- VALID, in its own transaction.
SET lock_timeout = '5s';

ALTER TABLE "better_supabase"."maintenance_request_material_lines"
  VALIDATE CONSTRAINT "bsb_maintenance_request_material_lines_description_check";
ALTER TABLE "better_supabase"."maintenance_request_material_lines"
  VALIDATE CONSTRAINT "bsb_maintenance_request_material_lines_invoice_ref_check";
ALTER TABLE "better_supabase"."maintenance_request_material_lines"
  VALIDATE CONSTRAINT "bsb_maintenance_request_material_lines_tax_rate_bps_check";
ALTER TABLE "better_supabase"."maintenance_request_material_lines"
  VALIDATE CONSTRAINT "bsb_maintenance_request_material_lines_unit_amount_check";
ALTER TABLE "better_supabase"."maintenance_request_material_lines"
  VALIDATE CONSTRAINT "bsb_maintenance_request_material_lines_unit_cost_check";
ALTER TABLE "better_supabase"."work_item_material_lines"
  VALIDATE CONSTRAINT "bsb_work_item_material_lines_description_check";
ALTER TABLE "better_supabase"."work_item_material_lines"
  VALIDATE CONSTRAINT "bsb_work_item_material_lines_invoice_ref_check";
ALTER TABLE "better_supabase"."work_item_material_lines"
  VALIDATE CONSTRAINT "bsb_work_item_material_lines_tax_rate_bps_check";
ALTER TABLE "better_supabase"."work_item_material_lines"
  VALIDATE CONSTRAINT "bsb_work_item_material_lines_unit_amount_check";
ALTER TABLE "better_supabase"."work_item_material_lines"
  VALIDATE CONSTRAINT "bsb_work_item_material_lines_unit_cost_check";
