SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.document_links_guard()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  if tg_op = 'DELETE' and current_setting('better_supabase.purge_tenant', true) = to_jsonb(old) ->> tg_argv[0] then
    if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and exists (
      select 1 from "better_supabase"."organization_deletions" x
      where x."tenant_id"::text = to_jsonb(old) ->> tg_argv[0]
        and x."cancelled_at" is null and x."purged_at" is null and x."purge_at" <= now()
    ) then
      return old;
    end if;
  end if;
  if tg_op = 'DELETE' then
    raise exception 'document links are append-only: release one instead of deleting it' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_APPEND_ONLY';
  end if;
  if old."released_at" is not null
    or (to_jsonb(new) - 'released_at' - 'released_by' - 'release_reason')
      is distinct from (to_jsonb(old) - 'released_at' - 'released_by' - 'release_reason') then
    raise exception 'document links are append-only: only a live link can be released, once' using errcode = 'PT409', hint = 'DOCUMENT_LINKS_APPEND_ONLY';
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.expense_line_guard()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  v_client boolean := current_user::text in ('authenticated', 'anon');
  v_state text;
begin
  if tg_op = 'DELETE' and current_setting('better_supabase.purge_tenant', true) = to_jsonb(old) ->> tg_argv[0] then
    if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and exists (
      select 1 from "better_supabase"."organization_deletions" x
      where x."tenant_id"::text = to_jsonb(old) ->> tg_argv[0]
        and x."cancelled_at" is null and x."purged_at" is null and x."purge_at" <= now()
    ) then
      return old;
    end if;
  end if;
  if pg_trigger_depth() > 1 then
    return coalesce(new, old);
  end if;
  foreach v_state in array array[
    case when tg_op <> 'INSERT' then "better_supabase"."expense_report_state"(old."report_id") end,
    case when tg_op <> 'DELETE' then "better_supabase"."expense_report_state"(new."report_id") end
  ] loop
    if v_state = 'locked' then
      raise exception 'an approved, reimbursed or cancelled report keeps its lines' using errcode = 'PT409', hint = 'EXPENSE_REPORT_LOCKED';
    end if;
    if v_client and v_state is distinct from 'open' and v_state is not null then
      raise exception 'only a draft or rejected report''s lines change' using errcode = 'PT409', hint = 'EXPENSE_REPORT_LOCKED';
    end if;
  end loop;
  return coalesce(new, old);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.printed_documents_guard()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
begin
  if tg_op = 'DELETE' and current_setting('better_supabase.purge_tenant', true) = to_jsonb(old) ->> tg_argv[0] then
    if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and exists (
      select 1 from "better_supabase"."organization_deletions" x
      where x."tenant_id"::text = to_jsonb(old) ->> tg_argv[0]
        and x."cancelled_at" is null and x."purged_at" is null and x."purge_at" <= now()
    ) then
      return old;
    end if;
  end if;
  raise exception 'printed documents never change: print the document again instead' using errcode = 'PT409', hint = 'PRINT_FORMATS_APPEND_ONLY';
end;
$function$;

CREATE OR REPLACE TRIGGER bsb_document_links_guard
  BEFORE DELETE OR UPDATE ON better_supabase.document_links
  FOR EACH ROW
  EXECUTE FUNCTION better_supabase.document_links_guard('tenant_id');

CREATE OR REPLACE TRIGGER bsb_expense_line_guard
  BEFORE INSERT OR DELETE OR UPDATE ON better_supabase.expense_lines
  FOR EACH ROW
  EXECUTE FUNCTION better_supabase.expense_line_guard('tenant_id');

CREATE OR REPLACE TRIGGER bsb_printed_documents_guard
  BEFORE DELETE OR UPDATE ON better_supabase.printed_documents
  FOR EACH ROW
  EXECUTE FUNCTION better_supabase.printed_documents_guard('tenant_id');

REVOKE ALL ON FUNCTION "better_supabase"."recount_maintenance_request_needs"(uuid[]) FROM "service_role";

GRANT EXECUTE ON FUNCTION "better_supabase"."recount_maintenance_request_needs"(uuid[]) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."recount_work_item_needs"(uuid[]) FROM "service_role";

GRANT EXECUTE ON FUNCTION "better_supabase"."recount_work_item_needs"(uuid[]) TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."collection_star_folders" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."collection_star_folders" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."contract_assets" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."contract_assets" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."coverage_decisions" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."coverage_decisions" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."lease_indexations" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."lease_indexations" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."lease_parties" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."lease_parties" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."lease_rent_free_periods" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."lease_rent_free_periods" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."maintenance_request_blockers" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."maintenance_request_blockers" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."maintenance_request_holds" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."maintenance_request_holds" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."product_bundle_items" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."product_bundle_items" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."purchase_order_line_origins" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."purchase_order_line_origins" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."rental_extras" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."rental_extras" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."rental_handovers" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."rental_handovers" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."status_action_requests" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."status_action_requests" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."stock_count_rounds" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."stock_count_rounds" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."stock_requests" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."stock_requests" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."supplier_returns" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."supplier_returns" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."support_requests" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."support_requests" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."support_sessions" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."support_sessions" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."work_item_blockers" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."work_item_blockers" TO "service_role";

REVOKE ALL ON TABLE "better_supabase"."work_item_holds" FROM "service_role";

GRANT DELETE, SELECT ON TABLE "better_supabase"."work_item_holds" TO "service_role";
