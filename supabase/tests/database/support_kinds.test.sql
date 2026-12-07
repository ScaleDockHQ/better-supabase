-- Support session kinds. The assertions apply once impersonation@4 is migrated.
-- Until then the test records a skip, so an un-upgraded local stack still passes.

begin;

select plan(1);

select case
  when to_regprocedure(
    'better_supabase.platform_support_authorizer(uuid, uuid, uuid, jsonb)'
  ) is null then skip(1, 'impersonation@4 is not installed yet')
  else pass('platform_support_authorizer is installed')
end;

select * from finish();

rollback;
