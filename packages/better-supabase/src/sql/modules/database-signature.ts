import type { BlockSqlDefinition } from "../module-types.ts";

import { enableRowSecurity } from "../emit/table.ts";
import { revokeTable } from "../shared.ts";

const TABLE = "better_supabase.database_signatures";

const HASH = "^sha256:[0-9a-f]{64}$";

const signatureSql =
  (): string => `-- The storage hash of the contract this database was brought to, newest last.
-- A stamped migration adds a row as it runs; better-supabase contract sign adds
-- one by hand. Only the owner reads or writes it.
create table if not exists ${TABLE} (
  id bigint generated always as identity primary key,
  storage text not null check (storage ~ '${HASH}'),
  previous text check (previous ~ '${HASH}'),
  signed_at timestamptz not null default now(),
  signed_by text not null default session_user
);
${enableRowSecurity(TABLE)}
${revokeTable(TABLE)}
revoke all on ${TABLE} from service_role;

-- Records that the schema now matches the contract with this storage hash.
-- Signing the current hash again adds nothing. A migration written for another
-- state than the recorded one still runs, with a warning: contract verify then
-- compares the schema itself.
create or replace function better_supabase.sign_database(storage text, previous text default null)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_current text;
begin
  lock table ${TABLE} in share row exclusive mode;

  select s.storage into v_current
  from ${TABLE} s
  order by s.id desc
  limit 1;

  if v_current = sign_database.storage then
    return;
  end if;

  if sign_database.previous is not null and v_current is distinct from sign_database.previous then
    raise warning 'This migration was written for the schema %, and the database is signed %.',
      sign_database.previous, coalesce(v_current, 'with nothing');
  end if;

  insert into ${TABLE} (storage, previous)
  values (sign_database.storage, v_current);
end;
$$;
revoke execute on function better_supabase.sign_database(text, text) from public, anon, authenticated, service_role;`;

export const DATABASE_SIGNATURE: BlockSqlDefinition = {
  name: "database-signature",
  title: "Which contract the database matches",
  description:
    "The database keeps the hash of the contract its schema was brought to. better-supabase contract stamp makes each migration sign it, and contract verify reports a database that is behind the app or that someone changed by hand.",
  requires: [],
  target: "schema",
  names: { options: [], tables: {} },
  build: signatureSql,
};
