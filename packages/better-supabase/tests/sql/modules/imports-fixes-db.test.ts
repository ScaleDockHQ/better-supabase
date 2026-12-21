import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

// One database for the import fixes: each test runs its block in a transaction
// that is rolled back, so the tests share the boot and not their rows.
const TENANT = "11111111-1111-4111-8111-111111111111";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create schema if not exists extensions;
create or replace function extensions.digest(data text, type text) returns bytea
language sql immutable as $$ select sha256(convert_to(data, 'UTF8')) $$;
`;

// App targets: a task numbered by the tasks block, and a parent and a child
// that names its parent by the parent's external key.
const APP = `
create function public.import_task(run uuid, item jsonb, subject_id text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform better_supabase.set_fixed_number('task', item -> 'data' ->> 'number', 'next_free');
  return jsonb_build_object('subjectId', better_supabase.create_task((item ->> 'tenant')::uuid,
    jsonb_build_object('title', item -> 'data' ->> 'title'), null) ->> 'id');
end;
$$;
create table public.parents (id uuid primary key default gen_random_uuid(), scope text not null, key text not null);
create table public.children (id uuid primary key default gen_random_uuid(), key text not null, parent_id uuid);
create function public.import_parent(run uuid, item jsonb, subject_id text) returns jsonb
language sql security definer set search_path = '' as $$
  insert into public.parents (scope, key) values (coalesce(item ->> 'scope', ''), item ->> 'key')
  returning jsonb_build_object('subjectId', id);
$$;
create function public.import_child(run uuid, item jsonb, subject_id text) returns jsonb
language sql security definer set search_path = '' as $$
  insert into public.children (key, parent_id) values (item ->> 'key', (item -> 'resolved' ->> 'parent')::uuid)
  returning jsonb_build_object('subjectId', id);
$$;`;

// The app's own column on the invoice line table; one test makes it required.
const LINE_TYPE = `alter table better_supabase.invoice_lines add column line_type text;`;

const APP_COLUMNS = {
  "better_supabase.invoice_lines": [{ name: "line_type", type: "text" }],
};

const OPTIONS = {
  modules: {
    queue: { options: { backend: "table" } },
    invoices: {
      options: { openItemLine: { fields: { line_type: "opening" } } },
    },
    imports: {
      options: {
        targets: {
          task: { subjectType: "task", write: "public.import_task" },
          parent: { subjectType: "parent", write: "public.import_parent" },
          child: {
            subjectType: "child",
            write: "public.import_child",
            refs: { parent: "parent" },
          },
        },
      },
    },
  },
  appColumns: APP_COLUMNS,
};

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

const START = `${SERVICE}
  v_run := (better_supabase.start_import_run('${TENANT}', 'legacy', '{}'::jsonb) ->> 'id')::uuid;
  perform better_supabase.mark_import_running(v_run);`;

describe("import fixes on one database", { timeout: 120_000 }, () => {
  let connection: PgliteConnection | undefined;

  /** Runs `block` in a transaction that is always rolled back. */
  const check = async (block: string): Promise<void> => {
    const driver = connection?.driver;

    if (!driver) {
      throw new Error("the database did not boot");
    }

    await driver.exec("begin");

    try {
      await driver.exec(block);
    } finally {
      await driver.exec("rollback");
    }
  };

  beforeAll(async () => {
    const lite = await getLite();

    if (!lite) {
      throw new Error("@supabase/lite is a devDependency of these tests");
    }

    connection = await lite.createPgliteConnection();
    await new lite.App({
      connection,
      auth: {
        enabled: true,
        jwt_secret: "x".repeat(32),
        publishable_key: "sb_publishable_test",
        secret_key: "sb_secret_test",
      },
    }).init();

    const files = renderBlocks(
      ["tasks", "numbering", "invoices", "imports"],
      OPTIONS,
    );

    await migrateLite(connection, [
      ROLES,
      APP,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
      LINE_TYPE,
    ]);

    for (const file of files.filter((each) => each.kind === "data")) {
      await connection.driver.exec(file.contents);
    }
  }, 120_000);

  afterAll(async () => {
    await connection?.close();
  });

  it("refuses a taken fixed number by default", async () => {
    await expect(
      check(`do $$
declare
  v_run uuid;
begin
  ${START}
  perform better_supabase.begin_import_session(v_run);
  perform better_supabase.set_fixed_number('task', 'TASK-7');
  perform better_supabase.create_task('${TENANT}', '{"title": "First"}'::jsonb, null);
  perform better_supabase.set_fixed_number('task', 'TASK-7');
  begin
    perform better_supabase.create_task('${TENANT}', '{"title": "Second"}'::jsonb, null);
    raise exception 'a taken fixed number was accepted';
  exception when unique_violation then
    null;
  end;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("takes the next free number with next_free and reports it", async () => {
    await expect(
      check(`do $$
declare
  v_run uuid;
  v_task jsonb;
begin
  ${START}
  perform better_supabase.begin_import_session(v_run);
  perform better_supabase.set_fixed_number('task', 'TASK-7');
  perform better_supabase.create_task('${TENANT}', '{"title": "First"}'::jsonb, null);
  perform better_supabase.set_fixed_number('task', 'TASK-7', 'next_free');
  v_task := better_supabase.create_task('${TENANT}', '{"title": "Second"}'::jsonb, null);
  if (v_task ->> 'number')::bigint <> 8 then
    raise exception 'expected the next free number 8, got %', v_task ->> 'number';
  end if;
  if current_setting('better_supabase.number_reassigned', true) <> 'TASK-7' then
    raise exception 'the reassigned number is not reported: %', current_setting('better_supabase.number_reassigned', true);
  end if;
  perform better_supabase.set_fixed_number('task', 'TASK-20', 'next_free');
  v_task := better_supabase.create_task('${TENANT}', '{"title": "Third"}'::jsonb, null);
  if (v_task ->> 'number')::bigint <> 20 then
    raise exception 'a free fixed number was not kept: %', v_task ->> 'number';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("reports the reassigned number as an item warning of the batch", async () => {
    await expect(
      check(`do $$
declare
  v_run uuid;
  v_out jsonb;
begin
  ${START}
  v_out := better_supabase.import_upsert_batch(v_run, 'task', '[
    {"key": "a", "data": {"number": "TASK-7", "title": "First"}},
    {"key": "b", "data": {"number": "TASK-7", "title": "Second"}}
  ]'::jsonb);
  if (v_out ->> 'inserted')::int <> 2 or jsonb_array_length(v_out -> 'errors') <> 0 then
    raise exception 'unexpected outcome %', v_out;
  end if;
  if (select count(*) from jsonb_array_elements(v_out -> 'warnings') w
      where w.value ->> 'code' = 'IMPORT_NUMBER_REASSIGNED' and w.value ->> 'key' = 'b') <> 1
    or (select count(*) from jsonb_array_elements(v_out -> 'warnings') w where w.value ->> 'code' = 'IMPORT_NUMBER_REASSIGNED') <> 1 then
    raise exception 'expected one IMPORT_NUMBER_REASSIGNED warning, on b: %', v_out;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("takes supplierReference at the top level of a purchase invoice and in attrs", async () => {
    const item = (key: string, extra: string): string =>
      `{"key": "${key}", "data": {"number": "${key}", "issuedOn": "2024-03-01", "currency": "EUR", "direction": "purchase",
        "lines": [{"description": "Parts", "quantity": 1, "unitAmount": "5000"}]${extra}}}`;

    await expect(
      check(`do $$
declare
  v_run uuid;
  v_out jsonb;
begin
  ${START}
  v_out := better_supabase.import_upsert_batch(v_run, 'invoice', '[
    ${item("P-1", `, "supplierReference": "SUP-001"`)},
    ${item("P-2", `, "attrs": {"supplierReference": "SUP-002"}`)}
  ]'::jsonb);
  if jsonb_array_length(v_out -> 'errors') <> 0 then
    raise exception 'errors %', v_out -> 'errors';
  end if;
  if (select supplier_reference from better_supabase.invoices where identifier = 'P-1') is distinct from 'SUP-001' then
    raise exception 'top-level supplierReference was dropped';
  end if;
  if (select supplier_reference from better_supabase.invoices where identifier = 'P-2') is distinct from 'SUP-002' then
    raise exception 'attrs supplierReference was dropped';
  end if;
  v_out := better_supabase.import_upsert_batch(v_run, 'invoice', '[
    ${item("P-1", `, "supplierReference": "SUP-101", "update": "apply"`)}
  ]'::jsonb);
  if (select supplier_reference from better_supabase.invoices where identifier = 'P-1') is distinct from 'SUP-101' then
    raise exception 'an applied update kept the old supplierReference: %', v_out;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("fills a required line column of an open item from openItemLine.fields", async () => {
    await expect(
      check(`alter table better_supabase.invoice_lines alter column line_type set not null;
do $$
declare
  v_run uuid;
  v_out jsonb;
begin
  ${START}
  v_out := better_supabase.import_upsert_batch(v_run, 'open_item', '[
    {"key": "OI-1", "data": {"number": "OI-1", "issuedOn": "2024-03-01", "currency": "EUR", "balance": "12500"}}
  ]'::jsonb);
  if jsonb_array_length(v_out -> 'errors') <> 0 then
    raise exception 'errors %', v_out -> 'errors';
  end if;
  if (select l.line_type from better_supabase.invoice_lines l
      join better_supabase.invoices i on i.id = l.parent_id where i.identifier = 'OI-1') is distinct from 'opening' then
    raise exception 'the line has no line_type';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("resolves a ref to the record of the item's own scope", async () => {
    await expect(
      check(`do $$
declare
  v_run uuid;
begin
  ${START}
  perform better_supabase.import_upsert_batch(v_run, 'parent',
    '[{"key": "K", "scope": "A", "data": {}}, {"key": "K", "scope": "B", "data": {}}]'::jsonb);
  perform better_supabase.import_upsert_batch(v_run, 'child',
    '[{"key": "C-A", "scope": "A", "data": {}, "refs": {"parent": "K"}},
      {"key": "C-B", "scope": "B", "data": {}, "refs": {"parent": "K"}}]'::jsonb);
  if exists (
    select 1 from public.children c left join public.parents p on p.id = c.parent_id
    where p.scope is distinct from right(c.key, 1)
  ) then
    raise exception 'a child links to the parent of another scope: %',
      (select jsonb_agg(jsonb_build_object('child', c.key, 'parentScope', p.scope))
       from public.children c left join public.parents p on p.id = c.parent_id);
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });

  it("refuses openItemLine fields that are no line column of the app", () => {
    expect(() =>
      renderBlocks(["invoices", "imports"], {
        modules: {
          invoices: { options: { openItemLine: { fields: { kind: "x" } } } },
        },
        appColumns: APP_COLUMNS,
      }),
    ).toThrow(/openItemLine.fields must be an object keyed by the columns/);
  });

  it("paginates hashes with export_import_hashes_page, skips details when requested, and handles >64-item batches with error fallback", async () => {
    await expect(
      check(`do $$
declare
  v_run uuid;
  v_out jsonb;
  v_summary jsonb;
  v_items jsonb := '[]'::jsonb;
  v_page1_count integer;
  v_page2_count integer;
  v_last record;
  i integer;
begin
  ${START}
  for i in 1 .. 70 loop
    v_items := v_items || jsonb_build_array(jsonb_build_object(
      'key', 'P-' || lpad(i::text, 3, '0'),
      'data', jsonb_build_object('note', 'row-' || i::text),
      'hash', 'h-' || i::text
    ));
  end loop;
  v_out := better_supabase.import_upsert_batch(v_run, 'parent', v_items);
  if (v_out ->> 'created')::integer <> 70 or jsonb_array_length(v_out -> 'errors') <> 0 then
    raise exception '70-item happy path failed: %', v_out;
  end if;

  -- Keyset pagination over import_records returns typed rows across pages.
  select count(*) into v_page1_count
    from better_supabase.export_import_hashes_page(
      '${TENANT}'::uuid, 'legacy', 'parent', 'primary', null, null, null, 30
    );
  select entity, scope, external_key into v_last
    from better_supabase.export_import_hashes_page(
      '${TENANT}'::uuid, 'legacy', 'parent', 'primary', null, null, null, 30
    )
    order by entity, scope, external_key desc
    limit 1;
  select count(*) into v_page2_count
    from better_supabase.export_import_hashes_page(
      '${TENANT}'::uuid, 'legacy', 'parent', 'primary',
      v_last.entity, v_last.scope, v_last.external_key, 100
    );
  if v_page1_count <> 30 or v_page2_count <> 40 then
    raise exception 'unexpected keyset page counts: % and %', v_page1_count, v_page2_count;
  end if;

  -- Multi-role pagination (p_role is null) with p_after_role does not skip trailing roles across pages.
  insert into better_supabase.import_records (tenant_id, source, entity, scope, external_key, role, subject_type, subject_id, content_hash, first_run_id, last_run_id)
  values
    ('${TENANT}'::uuid, 'multi', 'doc', '', 'K-1', 'alpha', 'parent', gen_random_uuid()::text, 'h1', v_run, v_run),
    ('${TENANT}'::uuid, 'multi', 'doc', '', 'K-1', 'beta', 'parent', gen_random_uuid()::text, 'h2', v_run, v_run),
    ('${TENANT}'::uuid, 'multi', 'doc', '', 'K-1', 'gamma', 'parent', gen_random_uuid()::text, 'h3', v_run, v_run),
    ('${TENANT}'::uuid, 'multi', 'doc', '', 'K-2', 'alpha', 'parent', gen_random_uuid()::text, 'h4', v_run, v_run);

  select entity, scope, external_key, role into v_last
    from better_supabase.export_import_hashes_page(
      '${TENANT}'::uuid, 'multi', null, null, null, null, null, 2
    )
    order by entity, scope, external_key, role
    offset 1 limit 1;
  if v_last.external_key <> 'K-1' or v_last.role <> 'beta' then
    raise exception 'unexpected multi-role page 1 cursor: %', v_last;
  end if;

  select count(*) into v_page2_count
    from better_supabase.export_import_hashes_page(
      '${TENANT}'::uuid, 'multi', null, null,
      v_last.entity, v_last.scope, v_last.external_key, 10, v_last.role
    );
  if v_page2_count <> 2 then
    raise exception 'expected 2 remaining rows (K-1/gamma and K-2/alpha), got %', v_page2_count;
  end if;

  -- Error fallback isolates a broken item while still committing valid siblings.
  alter table public.children alter column parent_id set not null;
  v_out := better_supabase.import_upsert_batch(v_run, 'child', '[
    {"key": "C-OK", "data": {}, "refs": {"parent": "P-001"}},
    {"key": "C-BAD", "data": {}, "refs": {"parent": "MISSING"}}
  ]'::jsonb);
  if (v_out ->> 'inserted')::integer <> 1 or jsonb_array_length(v_out -> 'errors') <> 1 then
    raise exception 'batch fallback isolation failed: %', v_out;
  end if;

  -- Lightweight poll omits errors array while full poll includes it.
  if jsonb_array_length(better_supabase.get_import_run(v_run) -> 'errors') <> 1 then
    raise exception 'get_import_run(run) should include errors';
  end if;
  v_summary := better_supabase.get_import_run(v_run, false);
  if jsonb_array_length(v_summary -> 'errors') <> 0 then
    raise exception 'get_import_run(run, false) should omit errors: %', v_summary;
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
