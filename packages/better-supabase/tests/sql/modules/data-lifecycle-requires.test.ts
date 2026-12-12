import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ALICE = "22222222-2222-4222-8222-222222222222";
const CAROL = "66666666-6666-4666-8666-666666666666";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
create schema if not exists storage;
create table if not exists storage.buckets (id text primary key, name text, public boolean, file_size_limit bigint, allowed_mime_types text[]);
create function storage.foldername(name text) returns text[] language sql immutable as $$ select '{}'::text[] $$;
create table if not exists storage.objects (id uuid, bucket_id text, name text, owner uuid);
create table public.contracts (id serial primary key, tenant_id uuid not null, salary integer);
create table public.notes (id serial primary key, tenant_id uuid not null, body text);
`;

const OPTIONS = {
  tables: {
    contracts: { tenant: "tenant_id" },
    "public.notes": { tenant: "tenant_id" },
  },
  exportRequires: { contracts: "compensation.read" },
};

// Only Carol holds compensation.read.
const SEED = `
create or replace function better_supabase.can_user(member uuid, scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$
  select permission <> 'compensation.read' or member = '${CAROL}'::uuid
$$;
insert into auth.users (id) values ('${ALICE}'), ('${CAROL}') on conflict do nothing;
insert into public.contracts (tenant_id, salary) values ('${TENANT}', 5000);
insert into public.notes (tenant_id, body) values ('${TENANT}', 'hello');
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

const BOOT = { timeout: 120_000 };

const sqlOf = (options: Readonly<Record<string, unknown>>): string =>
  renderBlocks(["data-lifecycle"], {
    modules: { "data-lifecycle": { options } },
  })
    .map((file) => file.contents)
    .join("\n");

/** The body of claim_data_export, the one function exportRequires changes. */
const claimOf = (sql: string): string => {
  const start = sql.indexOf(
    'create or replace function "better_supabase"."claim_data_export"',
  );

  if (start === -1) {
    throw new Error("claim_data_export is not in the rendered SQL");
  }

  return sql.slice(start, sql.indexOf("$$;", start));
};

describe("data-lifecycle exportRequires", BOOT, () => {
  it("leaves out the tables whose key the requester lacks and lists them", async () => {
    const files = renderBlocks(["data-lifecycle"], {
      modules: { "data-lifecycle": { options: OPTIONS } },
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
        SEED,
        `do $$
declare
  v_id uuid;
  v_claim jsonb;
  v_hint text;
begin
  ${SERVICE}
  insert into better_supabase.data_exports (subject, tenant_id, requested_by)
    values ('organization', '${TENANT}', '${ALICE}') returning id into v_id;
  v_claim := better_supabase.claim_data_export(v_id);
  if v_claim -> 'tables' ? 'public.contracts' or not v_claim -> 'tables' ? 'public.notes'
    or v_claim -> 'skipped' <> '[{"table": "public.contracts", "permission": "compensation.read"}]'::jsonb then
    raise exception 'Alice''s export claims %', v_claim;
  end if;
  begin
    perform better_supabase.data_export_rows(v_id, 'public.contracts');
    raise exception 'Alice''s export read the contracts';
  exception when others then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from 'DATA_EXPORT_TABLE_FORBIDDEN' then
      raise exception 'expected DATA_EXPORT_TABLE_FORBIDDEN, got % (%)', v_hint, sqlerrm;
    end if;
  end;
  if jsonb_array_length(better_supabase.data_export_rows(v_id, 'public.notes') -> 'rows') <> 1 then
    raise exception 'Alice''s export lost the notes';
  end if;
  perform better_supabase.complete_data_export(v_id, '{}');
  insert into better_supabase.data_exports (subject, tenant_id, requested_by)
    values ('organization', '${TENANT}', '${CAROL}') returning id into v_id;
  v_claim := better_supabase.claim_data_export(v_id);
  if not v_claim -> 'tables' ?& array['public.contracts', 'public.notes']
    or v_claim -> 'skipped' <> '[]'::jsonb then
    raise exception 'Carol''s export claims %', v_claim;
  end if;
  perform better_supabase.complete_data_export(v_id, '{}');
  insert into better_supabase.data_exports (subject, tenant_id)
    values ('organization', '${TENANT}') returning id into v_id;
  v_claim := better_supabase.claim_data_export(v_id);
  if v_claim -> 'tables' ? 'public.contracts' then
    raise exception 'an export without a requester claims %', v_claim;
  end if;
end;
$$;`,
      ],
    });

    expect(stack.url).not.toBe("");
  });

  it("renders nothing extra without the option", () => {
    expect(claimOf(sqlOf({ tables: OPTIONS.tables }))).not.toContain(
      "'skipped'",
    );
  });

  it("refuses a table organization exports don't read and a bad key", () => {
    expect(() =>
      sqlOf({ ...OPTIONS, exportRequires: { "public.payslips": "x.read" } }),
    ).toThrow(/is not a table organization exports read/u);
    expect(() =>
      sqlOf({ ...OPTIONS, exportRequires: { contracts: "" } }),
    ).toThrow(/must be a permission key/u);
    expect(() => sqlOf({ ...OPTIONS, exportRequires: ["contracts"] })).toThrow(
      /must be an object/u,
    );
  });

  it("checks an autoTables entry against its schemas, exclude and the tables the schema files create", () => {
    const auto = (
      exportRequires: Readonly<Record<string, string>>,
      declaredTables?: readonly string[],
    ): string =>
      renderBlocks(["data-lifecycle"], {
        modules: {
          "data-lifecycle": {
            options: {
              autoTables: { tenant: "tenant_id", exclude: ["public.*_log"] },
              exportRequires,
            },
          },
        },
        ...(declaredTables === undefined ? {} : { declaredTables }),
      })
        .map((file) => file.contents)
        .join("\n");

    expect(claimOf(auto({ contracts: "compensation.read" }))).toContain(
      "'skipped'",
    );
    expect(
      claimOf(auto({ contracts: "compensation.read" }, ["public.contracts"])),
    ).toContain("'skipped'");
    expect(() =>
      auto({ contrcts: "compensation.read" }, ["public.contracts"]),
    ).toThrow(/public\.contrcts is not a table the schema files create/u);
    expect(() => auto({ "hr.contracts": "compensation.read" })).toThrow(
      /hr\.contracts is not a table organization exports read/u,
    );
    expect(() => auto({ access_log: "compensation.read" })).toThrow(
      /public\.access_log is not a table organization exports read/u,
    );
  });
});
