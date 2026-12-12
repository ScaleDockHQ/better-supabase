import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ADMIN = "22222222-2222-4222-8222-222222222222";
const UTRECHT_MANAGER = "33333333-3333-4333-8333-333333333333";
const OWNER_ONLY = "44444444-4444-4444-8444-444444444444";
const BOSS = "55555555-5555-4555-8555-555555555555";
const UTRECHT = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const AMSTERDAM = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const C_UTRECHT = "c1c1c1c1-c1c1-41c1-81c1-c1c1c1c1c1c1";
const C_AMSTERDAM = "c2c2c2c2-c2c2-42c2-82c2-c2c2c2c2c2c2";
const C_NONE = "c3c3c3c3-c3c3-43c3-83c3-c3c3c3c3c3c3";

const SUBJECTS = {
  customer: { table: "public.customers", tenant: "organization_id" },
  invoice: { table: "public.invoices", tenant: "organization_id" },
};

const ON = {
  customer: {
    scopes: {
      branch: { column: "branch_id" },
      mine: { column: "owner_id", relation: "owner" },
    },
  },
  invoice: { scopes: { customer: { column: "customer_id", via: "customer" } } },
};

const modules = (on: unknown = ON): AnyBlocksConfig =>
  // SAFETY: the rejection cases pass malformed values on purpose.
  ({ "row-scopes": { on } }) as AnyBlocksConfig;

const sqlOf = (on: unknown): string =>
  renderBlocks(["row-scopes", "subjects"], {
    subjects: SUBJECTS,
    modules: modules(on),
  })
    .filter((file) => file.module === "row-scopes")
    .map((file) => file.contents)
    .join("\n");

const STUBS = `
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
  branch_id uuid,
  owner_id uuid,
  name text not null
);
create table public.invoices (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null,
  customer_id uuid,
  total bigint
);
alter table public.customers enable row level security;
alter table public.invoices enable row level security;
create policy customers_all on public.customers for all to authenticated using (true) with check (true);
create policy invoices_all on public.invoices for all to authenticated using (true) with check (true);
grant select, insert, update, delete on public.customers, public.invoices to authenticated;
create table public.grants (user_id uuid not null, permission text not null);
grant select on public.grants to authenticated;
`;

const ACCESS = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$
  select exists (select 1 from public.grants g where g.user_id = auth.uid() and g.permission = can.permission)
$$;
create or replace function better_supabase.tenant_ids_with(permission text)
returns setof uuid language sql stable as $$
  select '${TENANT}'::uuid where exists (select 1 from public.grants g where g.user_id = auth.uid() and g.permission = tenant_ids_with.permission)
$$;
insert into auth.users (id) values ('${ADMIN}'), ('${UTRECHT_MANAGER}'), ('${OWNER_ONLY}'), ('${BOSS}') on conflict do nothing;
insert into public.grants values ('${ADMIN}', 'row_scopes.manage');
insert into public.customers (id, organization_id, branch_id, owner_id, name) values
  ('${C_UTRECHT}', '${TENANT}', '${UTRECHT}', '${OWNER_ONLY}', 'Utrecht BV'),
  ('${C_AMSTERDAM}', '${TENANT}', '${AMSTERDAM}', '${BOSS}', 'Amsterdam BV'),
  ('${C_NONE}', '${TENANT}', null, null, 'Nowhere BV');
insert into public.invoices (organization_id, customer_id, total) values
  ('${TENANT}', '${C_UTRECHT}', 1), ('${TENANT}', '${C_AMSTERDAM}', 2), ('${TENANT}', null, 3);
grant usage on schema auth to authenticated;
`;

const as = (user: string): string =>
  `perform set_config('request.jwt.claims', '{"sub":"${user}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);`;

const count = (table: string): string =>
  `(select count(*) from public.${table})`;

const CHECK = `do $$
declare
  v_scope jsonb;
  v_id uuid;
  v_owner uuid;
begin
  set local role authenticated;
  ${as(UTRECHT_MANAGER)}
  begin
    perform better_supabase.assign_row_scope('${TENANT}', '${UTRECHT_MANAGER}', 'branch', '${UTRECHT}');
    raise exception 'a user assigned themselves a scope';
  exception when insufficient_privilege then null;
  end;
  ${as(ADMIN)}
  v_scope := better_supabase.assign_row_scope('${TENANT}', '${UTRECHT_MANAGER}', 'branch', '${UTRECHT}', null, true);
  v_id := (v_scope ->> 'id')::uuid;
  perform better_supabase.assign_row_scope('${TENANT}', '${UTRECHT_MANAGER}', 'branch', '${UTRECHT}', array['customer', 'invoice'], true);
  v_owner := (better_supabase.assign_row_scope('${TENANT}', '${OWNER_ONLY}', 'mine') ->> 'id')::uuid;
  begin
    perform better_supabase.assign_row_scope('${TENANT}', '${BOSS}', 'region', '${UTRECHT}');
    raise exception 'unknown kind allowed';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform better_supabase.assign_row_scope('${TENANT}', '${BOSS}', 'branch');
    raise exception 'link scope without a value allowed';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform better_supabase.assign_row_scope('${TENANT}', '${BOSS}', 'mine', '${UTRECHT}');
    raise exception 'owner scope with a value allowed';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform better_supabase.assign_row_scope('${TENANT}', '${BOSS}', 'branch', '${UTRECHT}', array['order']);
    raise exception 'applies_to outside the record types allowed';
  exception when sqlstate '22023' then null;
  end;
  if jsonb_array_length(better_supabase.list_row_scopes('${TENANT}', '${UTRECHT_MANAGER}')) <> 1 then
    raise exception 'assigning the same value again made a second row';
  end if;

  ${as(UTRECHT_MANAGER)}
  if ${count("customers")} <> 2 then raise exception 'the branch manager sees % customers', ${count("customers")}; end if;
  if (select count(*) from public.customers where id = '${C_AMSTERDAM}') <> 0 then
    raise exception 'the branch manager sees Amsterdam';
  end if;
  if ${count("invoices")} <> 2 then raise exception 'the branch manager sees % invoices', ${count("invoices")}; end if;
  if jsonb_array_length(better_supabase.list_row_scopes('${TENANT}')) <> 1 then
    raise exception 'the user does not read their own scopes';
  end if;
  begin
    perform better_supabase.list_row_scopes('${TENANT}', '${BOSS}');
    raise exception 'read another user''s scopes';
  exception when insufficient_privilege then null;
  end;
  update public.customers set name = 'Utrecht 2' where id = '${C_AMSTERDAM}';
  if (select name from public.customers where id = '${C_UTRECHT}') <> 'Utrecht BV' then
    raise exception 'update touched the wrong row';
  end if;
  begin
    insert into public.customers (organization_id, branch_id, name) values ('${TENANT}', '${AMSTERDAM}', 'x');
    raise exception 'inserted outside the scope';
  exception when insufficient_privilege then null;
  end;
  insert into public.customers (organization_id, name) values ('${TENANT}', 'defaulted');
  if (select branch_id from public.customers where name = 'defaulted') is distinct from '${UTRECHT}'::uuid then
    raise exception 'the default branch was not applied';
  end if;
  begin
    update public.customers set branch_id = '${AMSTERDAM}' where name = 'defaulted';
    raise exception 'moved a row out of the scope';
  exception when insufficient_privilege then null;
  end;

  ${as(OWNER_ONLY)}
  if ${count("customers")} <> 3 then raise exception 'the owner scope sees % customers', ${count("customers")}; end if;

  ${as(BOSS)}
  if ${count("customers")} <> 4 then raise exception 'an unscoped user sees % customers', ${count("customers")}; end if;

  ${as(ADMIN)}
  if not better_supabase.revoke_row_scope(v_id) then raise exception 'revoke failed'; end if;
  if better_supabase.revoke_row_scope(v_id) then raise exception 'revoked twice'; end if;
  ${as(UTRECHT_MANAGER)}
  begin
    perform better_supabase.revoke_row_scope('${C_NONE}');
  exception when insufficient_privilege then raise exception 'unknown id raised';
  end;
  if jsonb_array_length(better_supabase.row_scope_kinds()) <> 3 then raise exception 'kinds'; end if;
  ${as(BOSS)}
  -- Another user's scope that the caller can't read answers as a missing one.
  if better_supabase.revoke_row_scope(v_owner) then raise exception 'revoked a scope it cannot read'; end if;
  ${as(OWNER_ONLY)}
  begin
    perform better_supabase.revoke_row_scope(v_owner);
    raise exception 'revoked without the permission';
  exception when insufficient_privilege then null;
  end;
end;
$$;`;

describe("row-scopes module", { timeout: 60_000 }, () => {
  it("narrows rows by link value, owner and linked record in the database", async () => {
    const files = renderBlocks(["row-scopes"], {
      subjects: SUBJECTS,
      modules: modules(),
    });

    await using stack = await liteStack({
      driver: "pglite",
      migrations: [
        STUBS,
        ...files
          .filter((file) => file.kind === "schema")
          .map((file) => file.contents),
      ],
      seed: [
        ...files
          .filter((file) => file.kind === "data")
          .map((file) => file.contents),
        ACCESS,
        CHECK,
      ],
    });

    expect(stack.url).not.toBe("");
  });
});

describe("row-scopes render", () => {
  it("renders restrictive policies and a default trigger per type", () => {
    const sql = sqlOf(ON);

    expect(sql).toContain("as restrictive");
    expect(sql).toContain("row_scope_tenants('branch', 'customer')");
    expect(sql).toContain("row_scope_tenants(null::text, 'invoice')");
    expect(sql).toContain("create trigger");
    expect(sql).toContain('"public"."invoices"."customer_id"');
  });

  it("renders no policy without record types", () => {
    expect(sqlOf({})).not.toContain("bsb_row_scopes on");
  });

  it("can make a null value invisible", () => {
    const sql = sqlOf({
      customer: {
        scopes: { branch: { column: "branch_id", nullVisible: false } },
      },
    });

    expect(sql).not.toContain('"branch_id" is null or');
  });

  it.each([
    [
      "an unknown type",
      { order: { scopes: { a: { column: "x" } } } },
      'register "order"',
    ],
    ["no scopes", { customer: {} }, "scopes must be an object"],
    ["an empty list", { customer: { scopes: {} } }, "at least one scope"],
    [
      "a bad kind",
      { customer: { scopes: { "Bad Kind": { column: "x" } } } },
      "is not a scope kind",
    ],
    [
      "a scope that is not an object",
      { customer: { scopes: { a: "x" } } },
      "must be { column",
    ],
    [
      "an unknown option",
      { customer: { scopes: { a: { column: "x", deep: 1 } } } },
      "is not an option",
    ],
    [
      "a bad column",
      { customer: { scopes: { a: { column: "X;" } } } },
      "must be a column name",
    ],
    [
      "a bad nullVisible",
      { customer: { scopes: { a: { column: "x", nullVisible: "no" } } } },
      "must be true or false",
    ],
    [
      "a bad relation",
      { customer: { scopes: { a: { column: "x", relation: "peer" } } } },
      "must be one of",
    ],
    [
      "via on a link",
      {
        customer: {
          scopes: { a: { column: "x", relation: "link", via: "invoice" } },
        },
      },
      "needs the via relation",
    ],
    [
      "via without a type",
      { customer: { scopes: { a: { column: "x", relation: "via" } } } },
      "must name the record type",
    ],
    [
      "via to itself",
      { customer: { scopes: { a: { column: "x", via: "customer" } } } },
      "must be another record type",
    ],
    [
      "via to an unknown type",
      { customer: { scopes: { a: { column: "x", via: "order" } } } },
      "must be another record type",
    ],
    [
      "one kind with two relations",
      {
        customer: { scopes: { a: { column: "x" } } },
        invoice: { scopes: { a: { column: "y", relation: "owner" } } },
      },
      "use one relation per kind",
    ],
  ])("rejects %s", (_, on, message) => {
    expect(() => sqlOf(on)).toThrow(message);
  });

  it("rejects too many scopes", () => {
    const scopes = Object.fromEntries(
      Array.from({ length: 21 }, (_, i) => [`k${String(i)}`, { column: "x" }]),
    );

    expect(() => sqlOf({ customer: { scopes } })).toThrow("at most 20");
  });
});
