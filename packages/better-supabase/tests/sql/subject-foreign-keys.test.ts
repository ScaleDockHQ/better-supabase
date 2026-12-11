import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../src/config/blocks.ts";
import type { SubjectsConfig } from "../../src/config/types/subjects.ts";

import { renderBlocks } from "../../src/sql/render.ts";
import { liteStack } from "../../src/testing/lite.ts";

const ORDER: SubjectsConfig = {
  order: { table: "public.orders", idType: "bigint", cascade: true },
};

function render(
  subjectColumns: unknown,
  options: {
    readonly subjects?: SubjectsConfig;
    readonly rerunnable?: boolean;
    readonly idTypes?: Readonly<
      Record<string, Readonly<Record<string, string>>>
    >;
    readonly shipments?: Readonly<Record<string, unknown>>;
    readonly ownTables?: Readonly<Record<string, string>>;
  } = {},
): string {
  // SAFETY: the tests pass invalid entries on purpose.
  const modules = {
    shipments: { ...options.shipments, subjectColumns },
  } as AnyBlocksConfig;

  return renderBlocks(["shipments"], {
    modules,
    subjects: options.subjects ?? ORDER,
    ...(options.rerunnable === undefined
      ? {}
      : { rerunnable: options.rerunnable }),
    ...(options.idTypes === undefined ? {} : { idTypes: options.idTypes }),
    ...(options.ownTables === undefined
      ? {}
      : { ownTables: options.ownTables }),
  })
    .filter((file) => file.module === "shipments" && file.kind === "schema")
    .map((file) => file.contents)
    .join("\n");
}

describe("blocks.<name>.subjectColumns", () => {
  it("adds a generated column, its foreign key and an index", () => {
    const sql = render({ shipments: { order: "order_id" } });

    expect(sql).toContain(
      `alter table "better_supabase"."shipments" add column "order_id" bigint generated always as (case when "subject_type" = 'order' then ("subject_id")::bigint end) stored;`,
    );
    expect(sql).toContain(
      `add constraint "shipments_order_id_fkey" foreign key ("order_id") references "public"."orders" ("id") on delete cascade;`,
    );
    expect(sql).toContain(
      `create index "shipments_order_id_idx" on "better_supabase"."shipments" ("order_id") where "order_id" is not null;`,
    );
  });

  it("keeps the statements re-runnable in the migrations workflow", () => {
    const sql = render(
      { shipments: { order: "order_id" } },
      { rerunnable: true },
    );

    expect(sql).toContain(`add column if not exists "order_id" bigint`);
    expect(sql).toContain(
      `drop constraint if exists "shipments_order_id_fkey"`,
    );
    expect(sql).toContain(
      `create index if not exists "shipments_order_id_idx"`,
    );
  });

  it("restricts deletes of a subject the registry doesn't cascade", () => {
    const sql = render(
      { shipments: { order: "order_id" } },
      { subjects: { order: { table: "public.orders", idType: "bigint" } } },
    );

    expect(sql).toContain(
      `references "public"."orders" ("id") on delete restrict;`,
    );
  });

  it("takes the table, id, type and delete rule of an unregistered type", () => {
    const sql = render({
      shipments: {
        invoice: {
          column: "invoice_id",
          table: "billing.invoices",
          id: "invoice_id",
          idType: "uuid",
          onDelete: "cascade",
        },
      },
    });

    expect(sql).toContain(
      `"invoice_id" uuid generated always as (case when "subject_type" = 'invoice' then ("subject_id")::uuid end) stored;`,
    );
    expect(sql).toContain(
      `foreign key ("invoice_id") references "billing"."invoices" ("invoice_id") on delete cascade;`,
    );
  });

  it("reads the id type from the schema files", () => {
    const sql = render(
      { shipments: { deal: { column: "deal_id", table: "deals" } } },
      { idTypes: { "public.deals": { id: "uuid" } } },
    );

    expect(sql).toContain(`"deal_id" uuid generated always as`);
  });

  it("keys the column with the tenant under sameTenant", () => {
    const sql = render({
      shipments: { order: { column: "order_id", sameTenant: true } },
    });

    expect(sql).toContain(
      `foreign key ("tenant_id", "order_id") references "public"."orders" ("organization_id", "id") on delete cascade;`,
    );
    expect(sql).toContain(
      `on "better_supabase"."shipments" ("tenant_id", "order_id") where "order_id" is not null;`,
    );
  });

  it("pairs a registered subject's own tenant column", () => {
    const sql = render(
      { shipments: { order: { column: "order_id", sameTenant: true } } },
      {
        subjects: {
          order: { table: "public.orders", idType: "bigint", tenant: "org_id" },
        },
      },
    );

    expect(sql).toContain(`references "public"."orders" ("org_id", "id")`);
  });

  it("adds nothing without the option", () => {
    expect(render(undefined)).not.toContain("subjectColumns");
  });

  it.each([
    ["a list", [], "must map a logical table"],
    [
      "an unknown table",
      { packages: { order: "order_id" } },
      'no table "packages"',
    ],
    ["an empty table entry", { shipments: {} }, "at least one subject type"],
    [
      "a bad type name",
      { shipments: { Order: "order_id" } },
      "lowercase letters",
    ],
    ["a number", { shipments: { order: 1 } }, "must be a column name or"],
    [
      "a bad column",
      { shipments: { order: "Order" } },
      "column must be a lowercase",
    ],
    [
      "an unknown key",
      { shipments: { order: { column: "order_id", cascade: true } } },
      "cascade is not an option",
    ],
    [
      "a column the table has",
      { shipments: { order: "carrier" } },
      'already has a column "carrier"',
    ],
    [
      "two types on one column",
      {
        shipments: {
          order: "order_id",
          quote: { column: "order_id", table: "quotes", idType: "uuid" },
        },
      },
      'already has a column "order_id"',
    ],
    [
      "an unregistered type",
      { shipments: { quote: "quote_id" } },
      "table is needed",
    ],
    [
      "an empty table",
      { shipments: { quote: { column: "quote_id", table: "" } } },
      "table is needed",
    ],
    [
      "a bad id",
      { shipments: { order: { column: "order_id", id: "Id" } } },
      "id must be a column name",
    ],
    [
      "an undeclared id type",
      { shipments: { quote: { column: "quote_id", table: "quotes" } } },
      "idType is needed",
    ],
    [
      "a bad id type",
      { shipments: { order: { column: "order_id", idType: "numeric" } } },
      "idType must be uuid",
    ],
    [
      "a bad delete rule",
      { shipments: { order: { column: "order_id", onDelete: "set null" } } },
      "onDelete must be",
    ],
    [
      "a bad sameTenant",
      { shipments: { order: { column: "order_id", sameTenant: "yes" } } },
      "sameTenant must be true or false",
    ],
  ])("rejects %s", (_name, entry, message) => {
    expect(() => render(entry)).toThrow(message);
  });

  it("rejects sameTenant for a subject without a tenant", () => {
    expect(() =>
      render(
        { shipments: { order: { column: "order_id", sameTenant: true } } },
        {
          subjects: {
            order: { table: "public.orders", idType: "bigint", tenant: false },
          },
        },
      ),
    ).toThrow("needs a subject with a tenant");
  });

  it("rejects a table whose subject columns are off", () => {
    expect(() =>
      render(
        { shipments: { order: "order_id" } },
        {
          shipments: {
            columns: { shipments: { subjectType: null, subjectId: null } },
          },
        },
      ),
    ).toThrow("maps subjectType or subjectId to null");
  });

  it("rejects a table the block runs over", () => {
    expect(() =>
      render(
        { shipments: { order: "order_id" } },
        {
          shipments: { tables: { shipments: "public.parcels" } },
          ownTables: { "public.parcels": "app.sql" },
        },
      ),
    ).toThrow("runs over your own table");
  });
});

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "99999999-9999-4999-8999-999999999999";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const APP = `
create table public.orders (
  id bigint primary key generated always as identity,
  organization_id uuid not null
);
create unique index orders_organization_id_id_key on public.orders (organization_id, id);
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

const ADDRESS = `'{"line1": "1 Main St", "city": "Utrecht", "country": "NL"}'::jsonb`;

async function run(subjectColumns: unknown, check: string): Promise<void> {
  // SAFETY: the entries are valid subjectColumns.
  const modules = { shipments: { subjectColumns } } as AnyBlocksConfig;
  const files = renderBlocks(["shipments"], { modules, subjects: ORDER });

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [
      ROLES,
      APP,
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

describe("typed subject columns in the database", { timeout: 60_000 }, () => {
  it("holds the id, rejects ids of no row and cascades deletes", async () => {
    await expect(
      run(
        { shipments: { order: "order_id" } },
        `do $$
declare
  v_order bigint;
  v_id uuid;
  v_failed text;
begin
  ${SERVICE}
  insert into public.orders (organization_id) values ('${TENANT}') returning id into v_order;
  v_id := (better_supabase.create_shipment('${TENANT}', ${ADDRESS}, ${ADDRESS}, '[{"weightGrams": 500}]'::jsonb, 'SHP-1', null, 'order', v_order::text) ->> 'id')::uuid;
  if (select order_id from better_supabase.shipments where id = v_id) is distinct from v_order then
    raise exception 'order_id is %', (select order_id from better_supabase.shipments where id = v_id);
  end if;
  begin
    update better_supabase.shipments set subject_id = '999999' where id = v_id;
    v_failed := 'missing order';
  exception when foreign_key_violation then
    null;
  end;
  begin
    update better_supabase.shipments set subject_id = 'abc' where id = v_id;
    v_failed := 'malformed id';
  exception when invalid_text_representation then
    null;
  end;
  if v_failed is not null then
    raise exception 'accepted a %', v_failed;
  end if;
  delete from public.orders where id = v_order;
  if exists (select 1 from better_supabase.shipments where id = v_id) then
    raise exception 'the shipment outlived its order';
  end if;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });

  it("refuses a subject of another tenant under sameTenant", async () => {
    await expect(
      run(
        { shipments: { order: { column: "order_id", sameTenant: true } } },
        `do $$
declare
  v_order bigint;
  v_other bigint;
  v_id uuid;
begin
  ${SERVICE}
  insert into public.orders (organization_id) values ('${TENANT}') returning id into v_order;
  insert into public.orders (organization_id) values ('${OTHER}') returning id into v_other;
  v_id := (better_supabase.create_shipment('${TENANT}', ${ADDRESS}, ${ADDRESS}, '[{"weightGrams": 500}]'::jsonb, 'SHP-1', null, 'order', v_order::text) ->> 'id')::uuid;
  begin
    update better_supabase.shipments set subject_id = v_other::text where id = v_id;
    raise exception 'pointed at another tenant''s order';
  exception when foreign_key_violation then
    null;
  end;
end;
$$;`,
      ),
    ).resolves.toBeUndefined();
  });
});
