-- better-supabase module: database-signature
-- @bsb-block database-signature@1 managed
-- @bsb-hash sha256:0506deabe3fe65eac44200dfc3219ed00b59698056f73d775d6c285a8d123bfd
-- The database keeps the hash of the contract its schema was brought to. better-supabase contract stamp makes each migration sign it, and contract verify reports a database that is behind the app or that someone changed by hand.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- The storage hash of the contract this database was brought to, newest last.
-- A stamped migration adds a row as it runs; better-supabase contract sign adds
-- one by hand. Only the owner reads or writes it.
create table better_supabase.database_signatures (
  id        bigint      generated always as identity primary key,
  storage   text        not null constraint bsb_database_signatures_storage_check
    check (storage ~ '^sha256:[0-9a-f]{64}$'),
  previous  text        constraint bsb_database_signatures_previous_check
    check (previous ~ '^sha256:[0-9a-f]{64}$'),
  signed_at timestamptz not null default now(),
  signed_by text        not null default session_user
);

alter table better_supabase.database_signatures
  enable row level security;

revoke all on better_supabase.database_signatures from public, anon, authenticated;

revoke all on better_supabase.database_signatures from service_role;

-- Records that the schema now matches the contract with this storage hash.
-- Signing the current hash again adds nothing. A migration written for another
-- state than the recorded one still runs, with a warning: contract verify then
-- compares the schema itself.
create or replace function better_supabase.sign_database (
  storage  text,
  previous text default null
)
  returns void
  language plpgsql
  security invoker
  set search_path = ''
  as $$
declare
  v_current text;
begin
  lock table better_supabase.database_signatures in share row exclusive mode;

  select s.storage into v_current
  from better_supabase.database_signatures s
  order by s.id desc
  limit 1;

  if v_current = sign_database.storage then
    return;
  end if;

  if sign_database.previous is not null and v_current is distinct from sign_database.previous then
    raise warning 'This migration was written for the schema %, and the database is signed %.',
      sign_database.previous, coalesce(v_current, 'with nothing');
  end if;

  insert into better_supabase.database_signatures (storage, previous)
  values (sign_database.storage, v_current);
end;
$$;

revoke execute
  on function better_supabase.sign_database(text, text)
  from public, anon, authenticated, service_role;
