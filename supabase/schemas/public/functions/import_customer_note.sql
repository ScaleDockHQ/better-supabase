-- Fixture import target for `imports.options.targets.customer_note`: a note
-- whose foreign key points at a customer the same run imports first, so the
-- pgTAP tests can show a dry run resolving an earlier entity's rows. It runs
-- as its caller, the imports module, after that checked the run's tenant.
create or replace function public.import_customer_note(run uuid, item jsonb, subject_id text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_id bigint;
begin
  if subject_id is null then
    insert into public.notes (organization_id, customer_id, body)
    values (
      (item ->> 'tenant')::uuid,
      (item -> 'resolved' ->> 'customer')::uuid,
      item -> 'data' ->> 'body'
    )
    returning id into v_id;
  else
    update public.notes n
    set body = item -> 'data' ->> 'body'
    where n.id = subject_id::bigint
    returning n.id into v_id;
  end if;

  return jsonb_build_object('subjectId', v_id::text);
end;
$$;

revoke execute on function public.import_customer_note(uuid, jsonb, text) from public, anon, authenticated;

grant execute on function public.import_customer_note(uuid, jsonb, text) to service_role;
