-- Every function with the human-only check (ADR 1395), called with nothing but
-- nulls: an agent, an OAuth client and a support session get
-- ACTOR_APPROVAL_FORBIDDEN before anything else runs. A person with a normal
-- session and the service role never get it; they fail on the empty arguments.
begin;
select plan(10);

-- Calls a function with a null for every argument and returns the hint of the
-- error it raises, null when it raises none.
create function public.hint_of(target regprocedure) returns text
language plpgsql security invoker as $$
declare
  v_hint text;
  v_call text;
begin
  select format('select * from %s(%s)', target::regproc,
      coalesce(string_agg(format('null::%s', format_type(t.type, null)), ', ' order by t.ordinality), ''))
    into v_call
  from pg_proc p
  left join lateral unnest(p.proargtypes::oid[]) with ordinality as t(type, ordinality) on true
  where p.oid = target
  group by p.oid;
  begin
    execute v_call;
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
  end;
  return v_hint;
end;
$$;
grant execute on function public.hint_of(regprocedure) to authenticated, service_role;

-- The check is the first statement. Four functions that check inside one branch
-- have their own cases below. A review of generated text and the answer to a
-- supplier's invoice do too, in ai_transparency and invoice_e_delivery.
create table public.human_only as
select p.oid::regprocedure as fn, p.proname::text as name
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'better_supabase'
  and p.prosrc like '%ACTOR_APPROVAL_FORBIDDEN%'
  and has_function_privilege('authenticated', p.oid, 'execute')
  and p.proname not in ('record_consent', 'transition_contract', 'run_subscription_billing', 'run_rental_billing', 'create_content_entry', 'update_content_entry', 'create_post', 'update_post', 'record_e_invoice_response', 'reserve_e_invoice_response', 'set_e_invoice_delivery_state');
grant select on public.human_only to authenticated, service_role;

select cmp_ok((select count(*)::int from public.human_only), '>=', 80, 'the functions with the check are found');

insert into better_supabase.contracts (id, tenant_id, owner_id, title, counterparty_type, counterparty_id, starts_on)
values ('00000000-0000-4000-8000-00000000ac01', '00000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a1', 'Draft', 'customer', '00000000-0000-4000-8000-00000000a001', '2026-01-01');

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","scope":"*","act":{"kind":"agent","sub":"agent-1","read_only":false}}', true);
select is(
  array(select h.name from public.human_only h where public.hint_of(h.fn) is distinct from 'ACTOR_APPROVAL_FORBIDDEN' order by 1),
  '{}'::text[],
  'an agent acting for the user is refused by every one'
);
select throws_ok(
  $$select better_supabase.record_consent(subject_type => 'customer', subject_id => '00000000-0000-4000-8000-00000000a001', purpose_key => 'none', status => 'granted')$$,
  '42501', 'Only the user may do this, not an agent or client acting for them', 'an agent can not give consent'
);
select throws_ok(
  $$select better_supabase.transition_contract('00000000-0000-4000-8000-00000000ac01', 'activate')$$,
  '42501', 'Only the user may do this, not an agent or client acting for them', 'an agent can not activate a contract'
);
select throws_ok(
  $$select better_supabase.run_subscription_billing('00000000-0000-4000-8000-000000000001')$$,
  '42501', 'Only the user may do this, not an agent or client acting for them', 'an agent can not bill'
);
select throws_ok(
  $$select better_supabase.run_rental_billing('00000000-0000-4000-8000-000000000001', pro_forma => false)$$,
  '42501', 'Only the user may do this, not an agent or client acting for them', 'an agent can not bill rentals'
);

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","client_id":"oauth-client"}', true);
select is(
  array(select h.name from public.human_only h where public.hint_of(h.fn) is distinct from 'ACTOR_APPROVAL_FORBIDDEN' order by 1),
  '{}'::text[],
  'an OAuth client is refused by every one'
);

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","act":{"kind":"support","sub":"00000000-0000-4000-8000-0000000000a2","session_id":"00000000-0000-4000-8000-0000000005e2","read_only":false}}', true);
select is(
  array(select h.name from public.human_only h where coalesce(public.hint_of(h.fn), '') not in ('ACTOR_APPROVAL_FORBIDDEN', 'ACTOR_READ_ONLY') order by 1),
  '{}'::text[],
  'a support session is refused by every one'
);

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated"}', true);
select is(
  array(select h.name from public.human_only h where public.hint_of(h.fn) = 'ACTOR_APPROVAL_FORBIDDEN' order by 1),
  '{}'::text[],
  'the user themselves is refused by none'
);

reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(
  array(select h.name from public.human_only h where public.hint_of(h.fn) = 'ACTOR_APPROVAL_FORBIDDEN' order by 1),
  '{}'::text[],
  'the service role is refused by none'
);
select * from finish();
rollback;
