import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";
import type { BlockSqlAccessProvider } from "../../../src/sql/module-types.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";
import { moduleProvider } from "../../fixtures/authorization-provider.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const HR = "22222222-2222-4222-8222-222222222222";
const PLANNER = "33333333-3333-4333-8333-333333333333";
const EMPLOYEE = "44444444-4444-4444-8444-444444444444";

const SUBJECTS = {
  employee: { table: "public.employees", tenant: "organization_id" },
};

const on = {
  employee: {
    fields: {
      salary: { read: "employees.read_pay" },
      phone: { read: "employees.read_pay", mask: "xxxx" },
      note: { write: "employees.write_note" },
    },
  },
};

const modules = (settings: unknown = on): AnyBlocksConfig =>
  // SAFETY: the rejection cases pass malformed values on purpose.
  ({ "field-access": { on: settings } }) as AnyBlocksConfig;

const sqlOf = (
  settings: unknown,
  layout: { accessProvider?: BlockSqlAccessProvider } = {},
): string =>
  renderBlocks(["field-access", "subjects"], {
    subjects: SUBJECTS,
    modules: modules(settings),
    ...layout,
  })
    .filter((file) => file.module === "field-access")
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
create table public.employees (
  id uuid primary key,
  organization_id uuid not null,
  name text not null,
  salary bigint,
  phone text,
  note text
);
alter table public.employees enable row level security;
create policy employees_read on public.employees for select to authenticated using (true);
create policy employees_write on public.employees for all to authenticated using (true) with check (true);
grant select, insert, update on public.employees to authenticated;
create table public.grants (user_id uuid not null, permission text not null);
grant select on public.grants to authenticated;
`;

const ACCESS = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$
  select exists (select 1 from public.grants g where g.user_id = auth.uid() and g.permission = can.permission)
$$;
insert into auth.users (id) values ('${HR}'), ('${PLANNER}') on conflict do nothing;
insert into public.grants values
  ('${HR}', 'employees.read_pay'), ('${HR}', 'employees.write_note');
insert into public.employees (id, organization_id, name, salary, phone, note)
values ('${EMPLOYEE}', '${TENANT}', 'Eva', 4200, '0612345678', 'n');
grant usage on schema auth to authenticated;
`;

const as = (user: string): string =>
  `perform set_config('request.jwt.claims', '{"sub":"${user}","role":"authenticated"}', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);`;

const BOOT = { timeout: 60_000 };

async function run(checks: readonly string[]): Promise<void> {
  const files = renderBlocks(["field-access"], {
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
      ...checks,
    ],
  });

  expect(stack.url).not.toBe("");
}

const CHECKS = [
  `do $$
declare
  v_row record;
  v_record jsonb;
begin
  set local role authenticated;
  ${as(PLANNER)}
  select * into v_row from public.employees_masked where id = '${EMPLOYEE}';
  if v_row.salary is not null then raise exception 'the planner reads the salary'; end if;
  if v_row.phone is distinct from 'xxxx' then raise exception 'the phone is not masked'; end if;
  if v_row.name <> 'Eva' then raise exception 'an unguarded column is masked'; end if;
  if (v_row.field_access -> 'salary' ->> 'read')::boolean then raise exception 'salary read'; end if;
  if (v_row.field_access -> 'name' ->> 'write')::boolean is not true then raise exception 'name write'; end if;
  v_record := better_supabase.masked_record('employee', '${EMPLOYEE}');
  if (v_record -> 'record' ->> 'salary') is not null or v_record -> 'record' ? 'field_access' then
    raise exception 'masked_record leaks';
  end if;
  ${as(HR)}
  select * into v_row from public.employees_masked where id = '${EMPLOYEE}';
  if v_row.salary is distinct from 4200 or v_row.phone is distinct from '0612345678' then
    raise exception 'hr does not read the values';
  end if;
  v_record := better_supabase.masked_record('employee', '${EMPLOYEE}');
  if (v_record -> 'fields' -> 'salary' ->> 'write')::boolean is not true then
    raise exception 'hr may not write the salary';
  end if;
  if better_supabase.masked_record('employee', gen_random_uuid()::text) is not null then
    raise exception 'an unknown record is found';
  end if;
  begin
    perform better_supabase.masked_record('order', 'x');
    raise exception 'unknown type allowed';
  exception when sqlstate '22023' then null;
  end;
end;
$$;`,
  `do $$
begin
  set local role authenticated;
  ${as(PLANNER)}
  update public.employees set name = 'Eve' where id = '${EMPLOYEE}';
  begin
    update public.employees set salary = 1 where id = '${EMPLOYEE}';
    raise exception 'planner wrote the salary';
  exception when insufficient_privilege then null;
  end;
  begin
    update public.employees set note = 'x' where id = '${EMPLOYEE}';
    raise exception 'planner wrote the note';
  exception when insufficient_privilege then null;
  end;
  update public.employees set note = note where id = '${EMPLOYEE}';
  begin
    insert into public.employees (id, organization_id, name, salary)
    values (gen_random_uuid(), '${TENANT}', 'Max', 9);
    raise exception 'planner inserted a salary';
  exception when insufficient_privilege then null;
  end;
  insert into public.employees (id, organization_id, name)
  values (gen_random_uuid(), '${TENANT}', 'Max');
  ${as(HR)}
  update public.employees set salary = 5000, note = 'y' where id = '${EMPLOYEE}';
  reset role;
  update public.employees set salary = 1 where id = '${EMPLOYEE}';
end;
$$;`,
  `do $$
declare
  v_map jsonb;
begin
  set local role authenticated;
  ${as(PLANNER)}
  v_map := better_supabase.field_permissions('${TENANT}', 'employee');
  if (v_map -> 'salary' ->> 'read')::boolean or (v_map -> 'note' ->> 'write')::boolean then
    raise exception 'planner decisions are wrong: %', v_map;
  end if;
  if jsonb_array_length(better_supabase.field_access_rules()) <> 3 then
    raise exception 'rules';
  end if;
  begin
    perform better_supabase.field_permissions('${TENANT}', 'order');
    raise exception 'unknown type allowed';
  exception when sqlstate '22023' then null;
  end;
end;
$$;`,
];

describe("field-access module", BOOT, () => {
  it("masks reads, lists the decisions and refuses guarded writes in the database", async () => {
    await expect(run(CHECKS)).resolves.toBeUndefined();
  });
});

describe("field-access render", () => {
  it("renders no view and no trigger without record types", () => {
    const sql = sqlOf({});

    expect(sql).not.toContain("create trigger");
    expect(sql).not.toContain("create or replace view");
    expect(sql).toContain("select '[]'::jsonb");
  });

  it("leaves the provider's masked view and guarded columns alone", () => {
    const provider: BlockSqlAccessProvider = {
      ...moduleProvider,
      fieldViews: {
        employees: { view: "app.employees_view", fieldsColumn: "fields" },
      },
      fieldWrites: { employees: { columns: ["salary", "phone", "note"] } },
    };

    const sql = sqlOf(on, { accessProvider: provider });

    expect(sql).not.toContain("create or replace view");
    expect(sql).not.toContain("create trigger");
    expect(sql).toContain('"app"."employees_view"');
    expect(sql).toContain("v_row - 'fields'");
  });

  it("guards the columns the provider does not list", () => {
    const sql = sqlOf(on, {
      accessProvider: {
        ...moduleProvider,
        fieldWrites: { employees: { columns: ["salary"] } },
      },
    });

    expect(sql).toContain('new."phone" is not null');
    expect(sql).not.toContain('new."salary" is not null');
  });

  it("reads a provider view without a fields column", () => {
    const sql = sqlOf(on, {
      accessProvider: {
        ...moduleProvider,
        fieldViews: { employees: { view: "employees_view" } },
      },
    });

    expect(sql).toContain("'fields', null::jsonb");
  });

  it.each([
    [
      "an unknown type",
      { order: { fields: { x: { read: "a.b" } } } },
      'register "order"',
    ],
    ["no fields", { employee: {} }, "fields must be an object"],
    ["an empty list", { employee: { fields: {} } }, "at least one column"],
    [
      "a bad column",
      { employee: { fields: { "Sa;": { read: "a.b" } } } },
      "is not a column name",
    ],
    [
      "a rule that is not an object",
      { employee: { fields: { salary: "a.b" } } },
      "must be { read?",
    ],
    [
      "an unknown option",
      { employee: { fields: { salary: { read: "a.b", hide: 1 } } } },
      "is not an option",
    ],
    [
      "no key",
      { employee: { fields: { salary: {} } } },
      "needs a read or a write",
    ],
    [
      "a bad key",
      { employee: { fields: { salary: { read: 5 } } } },
      "must be a permission key",
    ],
    [
      "a mask without read",
      { employee: { fields: { salary: { write: "a.b", mask: "x" } } } },
      "needs a read key",
    ],
    [
      "a mask that is not text",
      { employee: { fields: { salary: { read: "a.b", mask: 5 } } } },
      "must be null or a text",
    ],
  ])("rejects %s", (_, settings, message) => {
    expect(() => sqlOf(settings)).toThrow(message);
  });

  it("rejects too many columns", () => {
    const fields = Object.fromEntries(
      Array.from({ length: 51 }, (_, i) => [`c${String(i)}`, { read: "a.b" }]),
    );

    expect(() => sqlOf({ employee: { fields } })).toThrow("at most 50");
  });
});
