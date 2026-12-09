-- The read share folds into the tasks read policy, so the table keeps one permissive select policy.
DROP POLICY "bsb_maintenance_requests_read" ON "better_supabase"."maintenance_requests";

DROP POLICY "bsb_tenant_scope_select" ON "better_supabase"."maintenance_requests";

DROP POLICY "bsb_record_shares_read" ON "better_supabase"."work_items";

DROP POLICY "bsb_tenant_scope_select" ON "better_supabase"."work_items";

DROP POLICY "bsb_work_items_read" ON "better_supabase"."work_items";

CREATE POLICY "bsb_maintenance_requests_read" ON "better_supabase"."maintenance_requests"
  FOR SELECT
  TO "authenticated"
  USING (((tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('facilities.read'::text) AS tenant_ids_with))) OR (id = ANY (ARRAY( SELECT (r.r)::uuid AS r
   FROM better_supabase.shared_record_ids('maintenance_request'::text, 'read'::text) r(r))))));

CREATE POLICY "bsb_tenant_scope_select" ON "better_supabase"."maintenance_requests"
  AS RESTRICTIVE
  FOR SELECT
  TO PUBLIC
  USING
    (((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) OR ((tenant_id = ANY (ARRAY( SELECT
    better_supabase.tenant_ids_with('facilities.read'::text) AS tenant_ids_with))) OR (id = ANY (ARRAY( SELECT (r.r)::uuid AS r
   FROM better_supabase.shared_record_ids('maintenance_request'::text, 'read'::text) r(r)))))));

CREATE POLICY "bsb_tenant_scope_select" ON "better_supabase"."work_items"
  AS RESTRICTIVE
  FOR SELECT
  TO PUBLIC
  USING
    (((tenant_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) OR ((tenant_id = ANY (ARRAY( SELECT
    better_supabase.tenant_ids_with('tasks.read'::text) AS tenant_ids_with))) OR (id = ANY (ARRAY( SELECT (r.r)::uuid AS r
   FROM better_supabase.shared_record_ids('work_item'::text, 'read'::text) r(r)))))));

CREATE POLICY "bsb_work_items_read" ON "better_supabase"."work_items"
  FOR SELECT
  TO "authenticated"
  USING (((tenant_id = ANY (ARRAY( SELECT better_supabase.tenant_ids_with('tasks.read'::text) AS tenant_ids_with))) OR (id = ANY (ARRAY( SELECT (r.r)::uuid AS r
   FROM better_supabase.shared_record_ids('work_item'::text, 'read'::text) r(r))))));
