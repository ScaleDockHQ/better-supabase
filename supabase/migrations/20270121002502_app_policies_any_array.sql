DROP POLICY "bsb_tenant_scope_delete" ON "public"."change_requests";

DROP POLICY "bsb_tenant_scope_insert" ON "public"."change_requests";

DROP POLICY "bsb_tenant_scope_select" ON "public"."change_requests";

DROP POLICY "bsb_tenant_scope_update" ON "public"."change_requests";

DROP POLICY "change_requests_delete" ON "public"."change_requests";

DROP POLICY "change_requests_insert" ON "public"."change_requests";

DROP POLICY "change_requests_select" ON "public"."change_requests";

DROP POLICY "change_requests_update" ON "public"."change_requests";

DROP POLICY "bsb_tenant_scope_delete" ON "public"."client_notes";

DROP POLICY "bsb_tenant_scope_insert" ON "public"."client_notes";

DROP POLICY "bsb_tenant_scope_select" ON "public"."client_notes";

DROP POLICY "bsb_tenant_scope_update" ON "public"."client_notes";

DROP POLICY "client_notes_delete" ON "public"."client_notes";

DROP POLICY "client_notes_insert" ON "public"."client_notes";

DROP POLICY "client_notes_select" ON "public"."client_notes";

DROP POLICY "client_notes_update" ON "public"."client_notes";

DROP POLICY "memberships_read" ON "public"."memberships";

DROP POLICY "organizations_member_select" ON "public"."organizations";

DROP POLICY "bsb_tenant_scope_delete" ON "public"."projects";

DROP POLICY "bsb_tenant_scope_insert" ON "public"."projects";

DROP POLICY "bsb_tenant_scope_select" ON "public"."projects";

DROP POLICY "bsb_tenant_scope_update" ON "public"."projects";

DROP POLICY "projects_delete" ON "public"."projects";

DROP POLICY "projects_insert" ON "public"."projects";

DROP POLICY "projects_select" ON "public"."projects";

DROP POLICY "projects_update" ON "public"."projects";

DROP POLICY "bsb_tenant_scope_delete" ON "public"."tasks";

DROP POLICY "bsb_tenant_scope_insert" ON "public"."tasks";

DROP POLICY "bsb_tenant_scope_select" ON "public"."tasks";

DROP POLICY "bsb_tenant_scope_update" ON "public"."tasks";

DROP POLICY "tasks_delete" ON "public"."tasks";

DROP POLICY "tasks_insert" ON "public"."tasks";

DROP POLICY "tasks_select" ON "public"."tasks";

DROP POLICY "tasks_update" ON "public"."tasks";

CREATE POLICY "bsb_tenant_scope_delete" ON "public"."change_requests"
  AS RESTRICTIVE
  FOR DELETE
  TO PUBLIC
  USING ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_insert" ON "public"."change_requests"
  AS RESTRICTIVE
  FOR INSERT
  TO PUBLIC
  WITH CHECK ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_select" ON "public"."change_requests"
  AS RESTRICTIVE
  FOR SELECT
  TO PUBLIC
  USING ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_update" ON "public"."change_requests"
  AS RESTRICTIVE
  FOR UPDATE
  TO PUBLIC
  USING ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))))
  WITH CHECK ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "change_requests_delete" ON "public"."change_requests"
  FOR DELETE
  TO "authenticated"
  USING
    (((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) AND ( SELECT better_supabase.actor_may_write() AS
    actor_may_write)));

CREATE POLICY "change_requests_insert" ON "public"."change_requests"
  FOR INSERT
  TO "authenticated"
  WITH
    CHECK
    (((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) AND ( SELECT better_supabase.actor_may_write() AS
    actor_may_write)));

CREATE POLICY "change_requests_select" ON "public"."change_requests"
  FOR SELECT
  TO "authenticated"
  USING ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "change_requests_update" ON "public"."change_requests"
  FOR UPDATE
  TO "authenticated"
  USING
    (((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) AND ( SELECT better_supabase.actor_may_write() AS
    actor_may_write)))
  WITH
    CHECK
    (((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) AND ( SELECT better_supabase.actor_may_write() AS
    actor_may_write)));

CREATE POLICY "bsb_tenant_scope_delete" ON "public"."client_notes"
  AS RESTRICTIVE
  FOR DELETE
  TO PUBLIC
  USING ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_insert" ON "public"."client_notes"
  AS RESTRICTIVE
  FOR INSERT
  TO PUBLIC
  WITH CHECK ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_select" ON "public"."client_notes"
  AS RESTRICTIVE
  FOR SELECT
  TO PUBLIC
  USING ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_update" ON "public"."client_notes"
  AS RESTRICTIVE
  FOR UPDATE
  TO PUBLIC
  USING ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))))
  WITH CHECK ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "client_notes_delete" ON "public"."client_notes"
  FOR DELETE
  TO "authenticated"
  USING
    (((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) AND ( SELECT better_supabase.actor_may_write() AS
    actor_may_write)));

CREATE POLICY "client_notes_insert" ON "public"."client_notes"
  FOR INSERT
  TO "authenticated"
  WITH
    CHECK
    (((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) AND ( SELECT better_supabase.actor_may_write() AS
    actor_may_write)));

CREATE POLICY "client_notes_select" ON "public"."client_notes"
  FOR SELECT
  TO "authenticated"
  USING ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "client_notes_update" ON "public"."client_notes"
  FOR UPDATE
  TO "authenticated"
  USING
    (((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) AND ( SELECT better_supabase.actor_may_write() AS
    actor_may_write)))
  WITH
    CHECK
    (((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) AND ( SELECT better_supabase.actor_may_write() AS
    actor_may_write)));

CREATE POLICY "memberships_read" ON "public"."memberships"
  FOR SELECT
  TO "authenticated"
  USING (((user_id = ( SELECT auth.uid() AS uid)) OR (organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids)))));

CREATE POLICY "organizations_member_select" ON "public"."organizations"
  FOR SELECT
  TO "authenticated"
  USING
    (((id = ( SELECT better_supabase.current_tenant_id() AS current_tenant_id)) OR (id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS
    member_organization_ids)))));

CREATE POLICY "bsb_tenant_scope_delete" ON "public"."projects"
  AS RESTRICTIVE
  FOR DELETE
  TO PUBLIC
  USING ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_insert" ON "public"."projects"
  AS RESTRICTIVE
  FOR INSERT
  TO PUBLIC
  WITH CHECK ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_select" ON "public"."projects"
  AS RESTRICTIVE
  FOR SELECT
  TO PUBLIC
  USING ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_update" ON "public"."projects"
  AS RESTRICTIVE
  FOR UPDATE
  TO PUBLIC
  USING ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))))
  WITH CHECK ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "projects_delete" ON "public"."projects"
  FOR DELETE
  TO "authenticated"
  USING
    (((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) AND ( SELECT better_supabase.actor_may_write() AS
    actor_may_write)));

CREATE POLICY "projects_insert" ON "public"."projects"
  FOR INSERT
  TO "authenticated"
  WITH
    CHECK
    (((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) AND ( SELECT better_supabase.actor_may_write() AS
    actor_may_write)));

CREATE POLICY "projects_select" ON "public"."projects"
  FOR SELECT
  TO "authenticated"
  USING ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "projects_update" ON "public"."projects"
  FOR UPDATE
  TO "authenticated"
  USING
    (((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) AND ( SELECT better_supabase.actor_may_write() AS
    actor_may_write)))
  WITH
    CHECK
    (((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) AND ( SELECT better_supabase.actor_may_write() AS
    actor_may_write)));

CREATE POLICY "bsb_tenant_scope_delete" ON "public"."tasks"
  AS RESTRICTIVE
  FOR DELETE
  TO PUBLIC
  USING ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_insert" ON "public"."tasks"
  AS RESTRICTIVE
  FOR INSERT
  TO PUBLIC
  WITH CHECK ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_select" ON "public"."tasks"
  AS RESTRICTIVE
  FOR SELECT
  TO PUBLIC
  USING ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "bsb_tenant_scope_update" ON "public"."tasks"
  AS RESTRICTIVE
  FOR UPDATE
  TO PUBLIC
  USING ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))))
  WITH CHECK ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "tasks_delete" ON "public"."tasks"
  FOR DELETE
  TO "authenticated"
  USING
    (((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) AND ( SELECT better_supabase.actor_may_write() AS
    actor_may_write)));

CREATE POLICY "tasks_insert" ON "public"."tasks"
  FOR INSERT
  TO "authenticated"
  WITH
    CHECK
    (((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) AND ( SELECT better_supabase.actor_may_write() AS
    actor_may_write)));

CREATE POLICY "tasks_select" ON "public"."tasks"
  FOR SELECT
  TO "authenticated"
  USING ((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))));

CREATE POLICY "tasks_update" ON "public"."tasks"
  FOR UPDATE
  TO "authenticated"
  USING
    (((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) AND ( SELECT better_supabase.actor_may_write() AS
    actor_may_write)))
  WITH
    CHECK
    (((organization_id = ANY (ARRAY( SELECT better_supabase.member_organization_ids() AS member_organization_ids))) AND ( SELECT better_supabase.actor_may_write() AS
    actor_may_write)));
