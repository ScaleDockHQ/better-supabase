import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../src/sql/render.ts";
import { liteStack } from "../../src/testing/lite.ts";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create table public.customers (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  name text,
  api_key text,
  status text not null default 'active',
  archived_at timestamptz,
  updated_at timestamptz not null default now()
);
create table public.keyless (organization_id uuid, name text);
`;

const ORG = "11111111-1111-4111-8111-111111111111";

/** Lite migrates and seeds PGlite in process; booting takes a second or more. */
const BOOT = { timeout: 60_000 };

async function run(check: string): Promise<void> {
  const files = renderBlocks(["audit"], { modules: { audit: {} } });

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [
      ROLES,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    ],
    seed: [
      ...files
        .filter((file) => file.kind === "data")
        .map((file) => file.contents),
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

const COUNT = (where: string, expected: number): string => `
do $$
declare n integer;
begin
  select count(*) into n from better_supabase.audit_events where ${where};
  if n <> ${expected} then
    raise exception 'expected ${expected} entries where ${where.replaceAll("'", "''")}, got %', n;
  end if;
end;
$$;`;

describe("audit(statement => true)", BOOT, () => {
  it("writes one entry per row from one insert per statement", async () => {
    await expect(
      run(`select better_supabase.audit('public.customers', ignore => '{updated_at}', redact => '{api_key}', statement => true);
insert into public.customers (organization_id, name, api_key)
  select '${ORG}', 'c' || i, 'secret' from generate_series(1, 3) i;
${COUNT(`op = 'insert' and tenant_id = '${ORG}' and event_type = 'customers.created'`, 3)}
update public.customers set name = upper(name), api_key = 'other';
${COUNT("op = 'update' and changed = '{api_key,name}' and new_record ->> 'api_key' = '[redacted]'", 3)}
update public.customers set updated_at = now() + interval '1 day';
${COUNT("op = 'update'", 3)}
update public.customers set id = gen_random_uuid() where name = 'C1';
${COUNT("op = 'delete'", 1)}
${COUNT("op = 'insert'", 4)}
delete from public.customers;
${COUNT("op = 'delete'", 4)}
do $$
begin
  if jsonb_typeof(better_supabase.audit_settings('public.customers') -> 'ignore') <> 'array' then
    raise exception 'settings';
  end if;
  perform better_supabase.unaudit('public.customers'::regclass);
  if exists (select 1 from pg_trigger where tgrelid = 'public.customers'::regclass and not tgisinternal) then
    raise exception 'unaudit left triggers';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it(
    "writes the restricted details of every row in one insert per table",
    async () => {
      const files = renderBlocks(["audit"], {
        modules: { audit: { options: { restricted: true } } },
      });

      await using stack = await liteStack({
        driver: "pglite",
        migrations: [
          ROLES,
          ...files
            .filter((file) => file.kind === "schema")
            .map((file) => file.contents),
        ],
        seed: [
          ...files
            .filter((file) => file.kind === "data")
            .map((file) => file.contents),
          `select better_supabase.audit('public.customers', ignore => '{updated_at}', redact => '{api_key}', statement => true);
insert into public.customers (organization_id, name, api_key)
  select '${ORG}', 'c' || i, 'secret' from generate_series(1, 48) i;
select set_config('request.headers', '{"user-agent":"bench"}', true);
update public.customers set name = upper(name), api_key = 'other';
do $$
declare n integer;
begin
  select count(*) into n from better_supabase.audit_events where op = 'insert';
  if n <> 48 then raise exception 'inserts: %', n; end if;
  select count(*) into n from better_supabase.audit_events where op = 'update';
  if n <> 48 then raise exception 'updates: %', n; end if;
  -- every entry has exactly one restricted row
  select count(*) into n from better_supabase.audit_events e
    join better_supabase.audit_events_restricted r on r.entry_id = e.id;
  if n <> 96 then raise exception 'restricted rows: %', n; end if;
  -- each restricted row belongs to the entry of the same customer, and redaction holds
  select count(*) into n from better_supabase.audit_events e
    join better_supabase.audit_events_restricted r on r.entry_id = e.id
    where e.op = 'update'
      and r.new_record ->> 'id' = e.record_id
      and r.new_record ->> 'name' like 'C%'
      and r.new_record ->> 'api_key' = '[redacted]'
      and r.changed_values -> 'name' ->> 'new' = r.new_record ->> 'name';
  if n <> 48 then raise exception 'unpaired restricted rows: %', n; end if;
end;
$$;`,
        ],
      });

      expect(stack.url).not.toBe("");
    },
    BOOT.timeout,
  );

  it("refuses tables and options it can't audit by statement", async () => {
    await expect(
      run(`do $$
begin
  begin
    perform better_supabase.audit('public.keyless', statement => true);
    raise exception 'audited a table without a primary key';
  exception when others then
    if sqlerrm not like '%needs a primary key%' then raise; end if;
  end;
  begin
    perform better_supabase.audit('public.customers', statement => true, deferred => true);
    raise exception 'combined deferred';
  exception when others then
    if sqlerrm not like '%does not combine%' then raise; end if;
  end;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});

describe("audit(archive_column => ...)", BOOT, () => {
  const steps = `insert into public.customers (organization_id, name) values ('${ORG}', 'a');
update public.customers set name = 'b';
update public.customers set archived_at = now(), status = 'archived';
update public.customers set name = 'c';
update public.customers set archived_at = null, status = 'active';`;

  it("records setting and clearing a soft-delete column as archived and restored", async () => {
    for (const statement of [false, true]) {
      await expect(
        run(`select better_supabase.audit('public.customers', archive_column => 'archived_at', statement => ${String(statement)});
${steps}
${COUNT("event_type = 'customers.updated'", 2)}
${COUNT("event_type = 'customers.archived' and op = 'update'", 1)}
${COUNT("event_type = 'customers.restored' and op = 'update'", 1)}`),
      ).resolves.toBeUndefined();
    }
  });

  it("compares a status column with archive_value", async () => {
    await expect(
      run(`select better_supabase.audit('public.customers', archive_column => 'status', archive_value => 'archived');
${steps}
${COUNT("event_type = 'customers.archived'", 1)}
${COUNT("event_type = 'customers.restored'", 1)}`),
    ).resolves.toBeUndefined();
  });

  it("keeps updated without an archive column", async () => {
    await expect(
      run(`select better_supabase.audit('public.customers');
${steps}
${COUNT("event_type = 'customers.updated'", 4)}`),
    ).resolves.toBeUndefined();
  });
});

describe("audit(redact_when, skip_when)", BOOT, () => {
  const FUNCTIONS = `create function public.not_internal(old_row jsonb, new_row jsonb)
returns boolean language sql immutable
as $$ select coalesce(new_row, old_row) ->> 'status' is distinct from 'internal' $$;
create function public.is_draft(old_row jsonb, new_row jsonb)
returns boolean language sql immutable
as $$ select coalesce(new_row, old_row) ->> 'status' = 'draft' $$;`;

  it("masks the redact columns only where redact_when holds and skips rows skip_when holds for", async () => {
    await expect(
      run(`${FUNCTIONS}
select better_supabase.audit('public.customers', redact => '{name}',
  redact_when => 'public.not_internal(jsonb, jsonb)', skip_when => 'public.is_draft(jsonb, jsonb)');
insert into public.customers (organization_id, name, status)
values ('${ORG}', 'Ada', 'internal'), ('${ORG}', 'Bob', 'partner'), ('${ORG}', 'Cy', 'draft');
${COUNT("new_record ->> 'status' = 'internal' and new_record ->> 'name' = 'Ada'", 1)}
${COUNT("new_record ->> 'status' = 'partner' and new_record ->> 'name' = '[redacted]'", 1)}
${COUNT("new_record ->> 'status' = 'draft'", 0)}
delete from public.customers where status = 'partner';
${COUNT("op = 'delete' and old_record ->> 'name' = '[redacted]'", 1)}`),
    ).resolves.toBeUndefined();
  });

  it("refuses the conditions with statement => true", async () => {
    await expect(
      run(`${FUNCTIONS}
do $$
begin
  perform better_supabase.audit('public.customers', statement => true, skip_when => 'public.is_draft(jsonb, jsonb)');
  raise exception 'combined skip_when';
exception when others then
  if sqlerrm not like '%does not combine%' then raise; end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});

describe("vector columns", BOOT, () => {
  const TABLE = `create table public.notes (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  body text not null,
  tsv tsvector generated always as (to_tsvector('simple'::regconfig, body)) stored
);`;

  it.each([
    ["row", "false"],
    ["statement", "true"],
  ])(
    "leaves a search vector out of the rows, for a %s trigger",
    async (_kind, statement) => {
      await expect(
        run(`${TABLE}
select better_supabase.audit('public.notes', statement => ${statement});
insert into public.notes (organization_id, body) values ('${ORG}', 'first draft');
${COUNT("op = 'insert' and new_record ->> 'body' = 'first draft' and not new_record ? 'tsv'", 1)}
update public.notes set body = 'second draft';
${COUNT("op = 'update' and changed = '{body}' and not new_record ? 'tsv' and not old_record ? 'tsv'", 1)}
alter table public.notes add column summary tsvector;
update public.notes set summary = to_tsvector('simple'::regconfig, 'later column');
${COUNT("op = 'update'", 1)}
delete from public.notes;
${COUNT("op = 'delete' and not old_record ? 'tsv' and not old_record ? 'summary'", 1)}
do $$
begin
  if better_supabase.audit_vector_columns('public.notes'::regclass) <> '{tsv,summary}' then
    raise exception 'vector columns: %', better_supabase.audit_vector_columns('public.notes'::regclass);
  end if;
  if better_supabase.audit_vector_columns('public.customers'::regclass) <> '{}' then
    raise exception 'customers has no vector column';
  end if;
end;
$$;`),
      ).resolves.toBeUndefined();
    },
  );
});
