import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

function render(modules: AnyBlocksConfig = {}): string {
  return renderBlocks(["tasks"], { modules })
    .filter((file) => file.module === "tasks")
    .map((file) => file.contents)
    .join("\n");
}

async function run(check: string): Promise<void> {
  const files = renderBlocks(["tasks"], {});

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
      `create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;`,
      "grant usage on schema auth to authenticated;",
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

describe("priced task material lines", () => {
  it("adds the price, cost, tax and invoice columns", () => {
    const sql = render();

    expect(sql).toContain(
      '"unit_amount" bigint constraint bsb_task_material_lines_unit_amount_check check ("unit_amount" >= 0),',
    );
    expect(sql).toContain('"invoice_ref" text constraint');
    expect(sql).not.toMatch(/,\n\s*\n\s*"rank"/u);
    expect(sql).toContain('"billable" boolean not null default true');
    expect(sql).toContain("mark_task_materials_invoiced");
    expect(sql).toContain("task_material_totals");
  });

  it("leaves the billing functions out when the columns map to null", () => {
    const sql = render({
      tasks: {
        columns: {
          materials: {
            description: null,
            unitAmount: null,
            unitCost: null,
            taxRateBps: null,
            billable: null,
            invoicedAt: null,
            invoiceRef: null,
          },
        },
      },
    });

    expect(sql).not.toContain("unit_amount");
    expect(sql).not.toContain("mark_task_materials_invoiced");
    expect(sql).not.toContain("task_material_totals");
    expect(sql).toContain("'billable', true");
  });

  it("keeps a cost without tax when only those columns are on", () => {
    const sql = render({
      tasks: {
        columns: {
          materials: { taxRateBps: null, invoicedAt: null, invoiceRef: null },
        },
      },
    });

    expect(sql).toContain("task_material_totals");
    expect(sql).toContain("'tax', 0::bigint");
    expect(sql).not.toContain("mark_task_materials_invoiced");
  });

  it("costs zero without a cost column", () => {
    expect(
      render({ tasks: { columns: { materials: { unitCost: null } } } }),
    ).toContain("'cost', null::bigint");
  });

  it(
    "prices, totals and invoices material lines",
    { timeout: 60_000 },
    async () => {
      await expect(
        run(`do $$
declare
  v_task uuid;
  v_a uuid;
  v_b uuid;
  v_c uuid;
  v_totals jsonb;
  v_marked jsonb;
  v_failed text;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  v_task := (better_supabase.create_task('${TENANT}', '{"title": "Replace the pump"}', '{}') ->> 'id')::uuid;
  v_a := (better_supabase.upsert_task_material_line(v_task, null, '{"description": "Pump", "quantity": 2, "unitAmount": 1250, "unitCost": 800, "taxRateBps": 2100}') ->> 'id')::uuid;
  v_b := (better_supabase.upsert_task_material_line(v_task, null, '{"description": "Seal", "quantity": 1.5, "unitAmount": 100, "taxRateBps": 900}') ->> 'id')::uuid;
  v_c := (better_supabase.upsert_task_material_line(v_task, null, '{"description": "Spare", "quantity": 1, "unitAmount": 999, "billable": false}') ->> 'id')::uuid;
  v_totals := better_supabase.task_material_totals(v_task);
  if v_totals <> '{"lines": 3, "amount": 3649, "tax": 539, "cost": 1600, "unbilledAmount": 2650}'::jsonb then
    raise exception 'totals %', v_totals;
  end if;
  perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"22222222-2222-4222-8222-222222222222"}', true);
  set local role authenticated;
  v_totals := better_supabase.task_material_totals(v_task);
  reset role;
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  if v_totals <> '{"lines": 3, "amount": 3649, "tax": 539, "cost": 1600, "unbilledAmount": 2650}'::jsonb then
    raise exception 'totals as a member %', v_totals;
  end if;
  begin
    perform better_supabase.mark_task_materials_invoiced(v_task, array[v_a, v_c], 'INV-1');
    v_failed := 'a line that is not billable';
  exception when sqlstate '22023' then
    null;
  end;
  if v_failed is not null then
    raise exception 'marked %', v_failed;
  end if;
  if (select invoiced_at from better_supabase.task_material_lines where id = v_a) is not null then
    raise exception 'a refused mark left line a invoiced';
  end if;
  v_marked := better_supabase.mark_task_materials_invoiced(v_task, array[v_a, v_b], ' INV-1 ');
  if jsonb_array_length(v_marked) <> 2
    or (select invoice_ref from better_supabase.task_material_lines where id = v_b) <> 'INV-1' then
    raise exception 'marked %', v_marked;
  end if;
  if (better_supabase.task_material_totals(v_task) ->> 'unbilledAmount')::bigint <> 0 then
    raise exception 'unbilled %', better_supabase.task_material_totals(v_task);
  end if;
  begin
    perform better_supabase.upsert_task_material_line(v_task, v_a, '{"quantity": 3}');
    v_failed := 'a change to an invoiced line';
  exception when sqlstate '22023' then
    null;
  end;
  begin
    perform better_supabase.mark_task_materials_invoiced(v_task, array[v_a], null);
    v_failed := 'an invoiced line twice';
  exception when sqlstate '22023' then
    null;
  end;
  begin
    perform better_supabase.mark_task_materials_invoiced(v_task, '{}', null);
    v_failed := 'no lines';
  exception when sqlstate '22023' then
    null;
  end;
  if v_failed is not null then
    raise exception 'accepted %', v_failed;
  end if;
  perform better_supabase.upsert_task_material_line(v_task, v_c, '{"unitAmount": null, "billable": null}');
  if (select jsonb_agg(x -> 'billable') from jsonb_array_elements(better_supabase.list_task_materials(v_task)) x where x ->> 'id' = v_c::text) <> '[true]'::jsonb
    or (select unit_amount from better_supabase.task_material_lines where id = v_c) is not null then
    raise exception 'list %', better_supabase.list_task_materials(v_task);
  end if;
end;
$$;`),
      ).resolves.toBeUndefined();
    },
  );
});
