-- Deleting the inviter's account sets invited_by to null, and accepting only
-- re-checks a named inviter's authority, so the open invitations of a deleted
-- inviter are revoked. Closed invitations keep their state.
begin;
insert into auth.users (id, email, email_confirmed_at, aud, role, instance_id) values
  ('00000000-0000-4000-8000-0000000071a1', 'inviter-removed@example.test', now(), 'authenticated', 'authenticated', '00000000-0000-0000-0000-000000000000');
insert into better_supabase.invitations (id, tenant_id, email, role, token_hash, expires_at, invited_by, accepted_at)
values
  ('00000000-0000-4000-8000-0000000071b1', '00000000-0000-4000-8000-000000000001', 'open-invitee@example.test', 'member',
    encode(extensions.digest('inviter-removed-open', 'sha256'), 'hex'), now() + interval '7 days', '00000000-0000-4000-8000-0000000071a1', null),
  ('00000000-0000-4000-8000-0000000071b2', '00000000-0000-4000-8000-000000000001', 'accepted-invitee@example.test', 'member',
    encode(extensions.digest('inviter-removed-accepted', 'sha256'), 'hex'), now() + interval '7 days', '00000000-0000-4000-8000-0000000071a1', now());
select plan(4);

delete from auth.users where id = '00000000-0000-4000-8000-0000000071a1';

select is(
  (select invited_by from better_supabase.invitations where id = '00000000-0000-4000-8000-0000000071b1'),
  null,
  'the foreign key clears the inviter'
);
select isnt(
  (select revoked_at from better_supabase.invitations where id = '00000000-0000-4000-8000-0000000071b1'),
  null,
  'the open invitation of a deleted inviter is revoked'
);
select is(
  (select revoked_at from better_supabase.invitations where id = '00000000-0000-4000-8000-0000000071b2'),
  null,
  'an accepted invitation is not revoked'
);
select is(
  (select better_supabase.invitation_preview('inviter-removed-open') ->> 'status'),
  'revoked',
  'the link shows the invitation as revoked'
);

select * from finish();
rollback;
