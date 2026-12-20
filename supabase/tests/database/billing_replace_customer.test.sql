begin;
insert into public.organizations (id, name, slug)
values ('00000000-0000-4000-8000-000000f20001', 'Acme', 'acme-pgtap-billing-replace'),
       ('00000000-0000-4000-8000-000000f20002', 'Globex', 'globex-pgtap-billing-replace');
select plan(7);

select is(
  better_supabase.link_billing_customer('00000000-0000-4000-8000-000000f20001', 'cus_pgtap_old'),
  'cus_pgtap_old',
  'the tenant starts with a linked customer'
);
select is(
  better_supabase.replace_billing_customer('00000000-0000-4000-8000-000000f20001', 'cus_pgtap_old', 'cus_pgtap_new'),
  'cus_pgtap_new',
  'the first replacement links the new customer'
);
select is(
  better_supabase.replace_billing_customer('00000000-0000-4000-8000-000000f20001', 'cus_pgtap_old', 'cus_pgtap_other'),
  'cus_pgtap_new',
  'a second replacement of the same customer returns the one already linked'
);
select is(
  (select stripe_customer_id from better_supabase.billing_customers
   where tenant_id = '00000000-0000-4000-8000-000000f20001'),
  'cus_pgtap_new',
  'the row holds the first replacement'
);
select is(
  better_supabase.link_billing_customer('00000000-0000-4000-8000-000000f20001', 'cus_pgtap_third'),
  'cus_pgtap_new',
  'linking does not overwrite the replacement'
);
select is(
  better_supabase.replace_billing_customer('00000000-0000-4000-8000-000000f20002', 'cus_pgtap_old', 'cus_pgtap_new'),
  null,
  'a tenant without a customer gets nothing linked'
);

set local role authenticated;
select throws_ok(
  $$select better_supabase.replace_billing_customer('00000000-0000-4000-8000-000000f20001', 'cus_pgtap_new', 'cus_pgtap_mine')$$,
  '42501',
  null,
  'members cannot replace the customer'
);

select * from finish();
rollback;
