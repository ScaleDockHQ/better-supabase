import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";
import type { LiteLayout } from "../../support/lite-layouts.ts";

import { moduleBody, renderBlocks } from "../../../src/sql/render.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";
const USER = "33333333-3333-4333-8333-333333333333";

// Clients archive, orders are deleted with their lines, notes have no record
// type. `import_order` writes its lines too; `find_client` adopts by name.
const APP = `
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end $$;
create schema if not exists extensions;
create or replace function extensions.digest(data text, type text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
create table public.clients (
  id uuid primary key default gen_random_uuid(), organization_id uuid not null, name text not null, tags text[] not null default '{}',
  shown text generated always as (upper(name)) stored, updated_at timestamptz not null default now(), archived_at timestamptz
);
create function public.touch() returns trigger language plpgsql as $$ begin new.updated_at := clock_timestamp(); return new; end $$;
create trigger touch before update on public.clients for each row execute function public.touch();
create table public.orders (
  id uuid primary key default gen_random_uuid(), organization_id uuid not null, client_id uuid references public.clients (id), total integer not null
);
create table public.order_lines (id bigint generated always as identity primary key, order_id uuid not null references public.orders (id) on delete cascade, label text);
create table public.invoices (id bigint generated always as identity primary key, order_id uuid not null references public.orders (id));
create table public.notes (id bigint generated always as identity primary key, body text not null);
create function public.import_client(run uuid, item jsonb, subject_id text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_id uuid := subject_id::uuid;
begin
  if v_id is null then
    insert into public.clients (organization_id, name, tags) values ((item ->> 'tenant')::uuid, item #>> '{data,name}', array['new']) returning id into v_id;
  else
    update public.clients set name = item #>> '{data,name}', tags = array['new', 'changed'] where id = v_id;
  end if;
  return jsonb_build_object('subjectId', v_id);
end $$;
create function public.find_client(tenant uuid, item jsonb) returns text
language sql stable security definer set search_path = '' as $$
  select id::text from public.clients where organization_id = tenant and name = item #>> '{data,known}' $$;
create function public.import_order(run uuid, item jsonb, subject_id text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_id uuid := subject_id::uuid;
begin
  if v_id is null then
    insert into public.orders (organization_id, client_id, total)
    values ((item ->> 'tenant')::uuid, (item #>> '{resolved,client}')::uuid, (item #>> '{data,total}')::integer) returning id into v_id;
  else
    update public.orders set total = (item #>> '{data,total}')::integer where id = v_id;
  end if;
  insert into public.order_lines (order_id, label) select v_id, l from jsonb_array_elements_text(coalesce(item #> '{data,lines}', '[]')) l;
  return jsonb_build_object('subjectId', v_id);
end $$;
create function public.import_note(run uuid, item jsonb, subject_id text) returns jsonb
language sql security definer set search_path = '' as $$
  insert into public.notes (body) values (item #>> '{data,body}') returning jsonb_build_object('subjectId', id) $$;
create function public.import_memo(run uuid, item jsonb, subject_id text) returns jsonb
language sql security definer set search_path = '' as $$ select public.import_note(run, item, subject_id) $$;
`;

const TARGETS = {
  client: {
    subjectType: "client",
    write: "public.import_client",
    naturalKey: "public.find_client",
  },
  order: {
    subjectType: "order",
    write: "public.import_order",
    refs: { client: "client" },
  },
  note: {
    subjectType: "note",
    write: "public.import_note",
    table: "public.notes",
  },
  memo: { subjectType: "memo", write: "public.import_memo" },
};

const optionsOf = (revert: unknown) => ({
  subjects: {
    client: {
      table: "public.clients",
      tenant: "organization_id",
      deletedAt: "archived_at",
    },
    order: { table: "public.orders", tenant: "organization_id" },
  },
  // SAFETY: the rejection case passes a malformed value on purpose.
  modules: {
    queue: { options: { backend: "table" } },
    imports: { options: { targets: TARGETS, revert } },
  } as AnyBlocksConfig,
});

const files = renderBlocks(["imports", "outbox", "audit"], optionsOf(true));

const contents = (kind: string): string[] =>
  files.filter((file) => file.kind === kind).map((file) => file.contents);

const LAYOUT: LiteLayout = {
  migrations: [APP, ...contents("schema")],
  seed: [
    ...contents("data"),
    `insert into auth.users (id) values ('${USER}') on conflict do nothing;`,
  ],
};

const db = liteLayouts([LAYOUT]);

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

const check = (body: string): Promise<void> =>
  db.run(
    LAYOUT,
    `do $$
declare
  v_run uuid;
  v_first uuid;
  v_out jsonb;
  v_hint text;
  v_count integer;
  v_row record;
begin
  ${SERVICE}
${body}
end $$;`,
  );

const items = (list: readonly Record<string, unknown>[]): string =>
  `'${JSON.stringify(list)}'::jsonb`;

/** Runs an import to the end and leaves its id in v_run. */
const imported = (
  batches: readonly (readonly [string, readonly Record<string, unknown>[]])[],
): string => `
  v_run := (better_supabase.start_import_run('${TENANT}', 'legacy') ->> 'id')::uuid;
  perform better_supabase.mark_import_running(v_run);${batches
    .map(
      ([entity, list]) => `
  v_out := better_supabase.import_upsert_batch(v_run, '${entity}', ${items(list)});
  if jsonb_array_length(v_out -> 'errors') > 0 then raise exception 'import: %', v_out; end if;`,
    )
    .join("")}
  perform better_supabase.finish_import_run(v_run);`;

const client = (key: string, name: string) => ({ key, data: { name } });

const reverts = (counts: Record<string, number>): string => `
  v_out := better_supabase.revert_import_run(v_run);
  if v_out ->> 'status' <> 'reverted' or v_out -> 'counts' <> '${JSON.stringify(counts)}' then
    raise exception 'revert: % %', v_out, (select jsonb_agg(to_jsonb(i)) from better_supabase.import_run_issues i);
  end if;`;

const conflict = (code: string): string => `
  if not exists (select 1 from better_supabase.import_run_issues where run_id = v_run and kind = 'conflict' and code = '${code}') then
    raise exception 'no ${code}: %', (select jsonb_agg(code) from better_supabase.import_run_issues);
  end if;`;

const refused = (statement: string, hint: string): string => `
  begin
    ${statement};
    raise exception 'expected ${hint}';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from '${hint}' then raise exception 'expected ${hint}, got %: %', v_hint, sqlerrm; end if;
  end;`;

describe("reverting an import run", { timeout: 120_000 }, () => {
  it("archives or deletes what the run created, with its lines and record map", async () => {
    await check(`
${imported([
  ["client", [client("c1", "Acme"), client("c2", "Beta")]],
  [
    "order",
    [
      {
        key: "o1",
        refs: { client: "c1" },
        data: { total: 5, lines: ["a", "b"] },
      },
    ],
  ],
  ["note", [{ key: "n1", data: { body: "hi" } }]],
])}
  if better_supabase.get_import_run(v_run) #>> '{revert,status}' <> 'available' then
    raise exception 'run: %', better_supabase.get_import_run(v_run);
  end if;
${reverts({ removed: 2, archived: 2 })}
  if (select count(*) from public.clients where archived_at is not null) <> 2
    or exists (select 1 from public.orders) or exists (select 1 from public.order_lines) or exists (select 1 from public.notes)
    or exists (select 1 from better_supabase.import_records) then
    raise exception 'rows are left';
  end if;
  if (select count(*) from better_supabase.outbox_events where type = 'import.reverted') <> 1
    or (select count(*) from better_supabase.audit_events where target_type = 'import' and record_id = v_run::text) <> 1 then
    raise exception 'the revert is not recorded';
  end if;
${reverts({ removed: 2, archived: 2 })}
  if (select count(*) from better_supabase.outbox_events where type = 'import.reverted') <> 1 then
    raise exception 'a second call recorded another event';
  end if;`);
  });

  it("puts old values back, and the next import updates the row again", async () => {
    await check(`
${imported([["client", [client("c1", "Acme")]]])}
  v_first := v_run;
${imported([["client", [client("c1", "Acme BV")]]])}
${reverts({ restored: 1 })}
  select * into v_row from public.clients;
  if v_row.name <> 'Acme' or v_row.tags <> array['new'] or v_row.shown <> 'ACME' or v_row.archived_at is not null then
    raise exception 'restored: %', v_row;
  end if;
${imported([["client", [client("c1", "Acme BV")]]])}
  if (select name from public.clients) <> 'Acme BV' then
    raise exception 'the record map kept the reverted content';
  end if;
  v_run := v_first;
${reverts({ conflicted: 1 })}
${conflict("IMPORT_REVERT_CHANGED")}`);
  });

  it("restores a row the import adopted and forgets the key", async () => {
    await check(`
  insert into public.clients (organization_id, name) values ('${TENANT}', 'Known');
${imported([["client", [{ key: "c1", data: { name: "Renamed", known: "Known" } }]]])}
${reverts({ restored: 1 })}
  if (select name from public.clients) <> 'Known' or exists (select 1 from better_supabase.import_records) then
    raise exception 'adopted row: %', (select name from public.clients);
  end if;`);
  });

  it("leaves what changed or was linked since, and says why", async () => {
    await check(`
${imported([
  ["client", [client("c1", "Acme"), client("c2", "Beta")]],
  [
    "order",
    [
      { key: "o1", data: { total: 1 } },
      { key: "o2", data: { total: 2, lines: ["a"] } },
      { key: "o3", data: { total: 3 } },
    ],
  ],
])}
  update public.clients set name = 'Edited' where name = 'Acme';
  insert into public.invoices (order_id) select id from public.orders where total = 1;
  insert into public.order_lines (order_id, label) select id, 'mine' from public.orders where total = 2;
${reverts({ removed: 1, archived: 1, conflicted: 3 })}
${conflict("IMPORT_REVERT_CHANGED")}
${conflict("IMPORT_REVERT_LINKED")}
${conflict("IMPORT_REVERT_REFUSED")}
  if jsonb_array_length(better_supabase.list_import_conflicts(v_run) -> 'rows') <> 3 then
    raise exception 'conflicts: %', better_supabase.list_import_conflicts(v_run);
  end if;
  if (select count(*) from public.clients where archived_at is null) <> 1 or (select count(*) from public.orders) <> 2
    or (select count(*) from better_supabase.import_records) <> 3 then
    raise exception 'a conflicting row was touched';
  end if;`);
  });

  it("reports an update that also wrote linked rows, and a target without a table", async () => {
    await check(`
${imported([["order", [{ key: "o1", data: { total: 1 } }]]])}
${imported([
  ["order", [{ key: "o1", data: { total: 2, lines: ["x"] } }]],
  ["memo", [{ key: "m1", data: { body: "hi" } }]],
])}
${reverts({ conflicted: 2 })}
${conflict("IMPORT_REVERT_UNSUPPORTED")}
  if (select total from public.orders) <> 2 then raise exception 'half restored'; end if;`);
  });

  it("goes in batches, undoes a key written twice once, and skips a deleted row", async () => {
    await check(`
${imported([
  [
    "client",
    [client("c1", "Acme"), client("c2", "Beta"), client("c3", "Gone")],
  ],
])}
${imported([
  ["client", [client("c1", "A2"), client("c2", "B2"), client("c3", "C2")]],
  ["client", [client("c1", "A3")]],
])}
  delete from public.clients where name = 'C2';
  v_out := better_supabase.revert_import_run(v_run, 1);
  if v_out ->> 'status' <> 'reverting' then raise exception 'first batch: %', v_out; end if;
${refused(`perform better_supabase.revert_import_run(gen_random_uuid())`, "IMPORT_NOT_FOUND")}
${reverts({ restored: 2, unchanged: 1 })}
  if (select array_agg(name order by name) from public.clients) <> array['Acme', 'Beta'] then
    raise exception 'names: %', (select array_agg(name order by name) from public.clients);
  end if;`);
  });

  it("refuses a dry run, an open run, an expired run and a caller without the permission", async () => {
    await check(`
  v_run := (better_supabase.start_import_run('${TENANT}', 'legacy', '{"dryRun": true}') ->> 'id')::uuid;
  perform better_supabase.mark_import_running(v_run);
  perform better_supabase.import_upsert_batch(v_run, 'client', ${items([client("c1", "Acme")])});
  perform better_supabase.finish_import_run(v_run);
${refused("perform better_supabase.revert_import_run(v_run)", "IMPORT_REVERT_UNAVAILABLE")}
  if exists (select 1 from better_supabase.import_changes) then raise exception 'a dry run recorded changes'; end if;
${imported([["client", [client("c1", "Acme")]]])}
  v_first := v_run;
  v_run := (better_supabase.start_import_run('${TENANT}', 'legacy') ->> 'id')::uuid;
${refused("perform better_supabase.revert_import_run(v_run)", "IMPORT_RUN_ACTIVE")}
${refused("perform better_supabase.revert_import_run(v_first)", "IMPORT_RUN_ACTIVE")}
  perform better_supabase.cancel_import_run(v_run);
  perform set_config('request.jwt.claims', '{"sub":"${USER}","role":"authenticated","tenant_id":"${OTHER}"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', '${USER}', true);
${refused("perform better_supabase.revert_import_run(v_first)", "IMPORT_NOT_FOUND")}
  ${SERVICE}
  update better_supabase.import_runs set finished_at = now() - interval '31 days' where id = v_first;
  perform better_supabase.import_chunk_maintenance();
  if exists (select 1 from better_supabase.import_changes) then raise exception 'old values were kept'; end if;
${refused("perform better_supabase.revert_import_run(v_first)", "IMPORT_REVERT_UNAVAILABLE")}`);
  });

  it("adds nothing unless revert is on, and refuses another value", () => {
    expect(moduleBody("imports", optionsOf(undefined))).not.toContain(
      "import_changes",
    );
    expect(moduleBody("imports", optionsOf({ keepFor: "90 days" }))).toContain(
      "interval '90 days'",
    );
    expect(() => moduleBody("imports", optionsOf({ keepFor: "soon" }))).toThrow(
      /revert is true or/u,
    );
  });
});
