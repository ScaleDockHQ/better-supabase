import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { renderBlocks } from "../../../src/sql/render.ts";
import { liteStack } from "../../../src/testing/lite.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const OTHER = "44444444-4444-4444-8444-444444444444";
const MEMBER = "22222222-2222-4222-8222-222222222222";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const NAMES = ["tasks", "invoices"] as const;

const defaultFiles = renderBlocks(NAMES, { modules: {} });

const defaultInvoiceSql = defaultFiles
  .filter((file) => file.module === "invoices")
  .map((file) => file.contents)
  .join("\n");

function render(modules?: AnyBlocksConfig): string {
  if (modules === undefined) {
    return defaultInvoiceSql;
  }

  return renderBlocks(NAMES, { modules })
    .filter((file) => file.module === "invoices")
    .map((file) => file.contents)
    .join("\n");
}

// The member may act only in TENANT; the service role may act anywhere.
async function run(
  check: string,
  files: ReturnType<typeof renderBlocks> = defaultFiles,
): Promise<void> {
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
returns boolean language sql stable as $$
  select scope_id = '${TENANT}'::uuid
    or coalesce(current_setting('request.jwt.claims', true)::jsonb ->> 'role', '') <> 'authenticated'
$$;`,
      "grant usage on schema auth to authenticated;",
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);`;

const AS_MEMBER = `perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"${MEMBER}"}', true);
  set local role authenticated;`;

describe("invoice_task_materials", () => {
  it("renders only with the tasks block's priced materials", () => {
    expect(render()).toContain('"invoice_task_materials"(invoice uuid');
    expect(
      renderBlocks(["invoices"], {})
        .map((file) => file.contents)
        .join("\n"),
    ).not.toContain("invoice_task_materials");
    expect(
      render({
        tasks: {
          columns: { materials: { invoicedAt: null, invoiceRef: null } },
        },
      }),
    ).not.toContain("invoice_task_materials");
  });

  it("copies the rate, cost and unit only when both tables have them", () => {
    expect(
      render({ tasks: { columns: { materials: { unitCost: null } } } }),
    ).not.toContain('"unit_cost", "unit", "position")');
    expect(render()).toContain(
      '"tax_rate_bps", "unit_cost", "unit", "position")',
    );
  });

  it(
    "bills materials onto a draft, refuses invoiced lines and keeps tenants apart",
    { timeout: 60_000 },
    async () => {
      await expect(
        run(`do $$
declare
  v_task uuid;
  v_foreign uuid;
  v_a uuid;
  v_b uuid;
  v_c uuid;
  v_d uuid;
  v_invoice uuid;
  v_other_invoice uuid;
  v_result jsonb;
  v_failed text;
begin
  ${SERVICE}
  v_task := (better_supabase.create_task('${TENANT}', '{"title": "Replace the pump"}', '{}') ->> 'id')::uuid;
  v_foreign := (better_supabase.create_task('${OTHER}', '{"title": "Elsewhere"}', '{}') ->> 'id')::uuid;
  v_a := (better_supabase.upsert_task_material_line(v_task, null, '{"description": "Pump", "quantity": 2, "unit": "pc", "unitAmount": 1250, "unitCost": 800, "taxRateBps": 2100}') ->> 'id')::uuid;
  v_b := (better_supabase.upsert_task_material_line(v_task, null, '{"description": "Seal", "quantity": 1.5, "unitAmount": 100, "taxRateBps": 900}') ->> 'id')::uuid;
  v_c := (better_supabase.upsert_task_material_line(v_task, null, '{"description": "Spare", "quantity": 1, "unitAmount": 999, "billable": false}') ->> 'id')::uuid;
  v_d := (better_supabase.upsert_task_material_line(v_task, null, '{"description": "Unpriced", "quantity": 1}') ->> 'id')::uuid;
  perform better_supabase.upsert_task_material_line(v_foreign, null, '{"description": "Foreign", "quantity": 1, "unitAmount": 500}');
  v_invoice := (better_supabase.create_invoice('${TENANT}', '{"title": "Pump", "currency": "EUR"}', '[{"description": "Labour", "quantity": 1, "unitAmount": "1000"}]') ->> 'id')::uuid;
  v_other_invoice := (better_supabase.create_invoice('${OTHER}', '{"title": "Other", "currency": "EUR"}', null) ->> 'id')::uuid;

  -- A listed line that is not billable, or not priced, refuses the whole call.
  begin
    perform better_supabase.invoice_task_materials(v_invoice, v_task, array[v_a, v_c]);
    v_failed := 'a line that is not billable';
  exception when sqlstate '22023' then
    null;
  end;
  begin
    perform better_supabase.invoice_task_materials(v_invoice, v_task, array[v_d]);
    v_failed := 'a line without a unit amount';
  exception when sqlstate '22023' then
    null;
  end;
  -- A work item of another organization is never billed, even by the service role.
  begin
    perform better_supabase.invoice_task_materials(v_invoice, v_foreign, null);
    v_failed := 'a work item of another organization';
  exception when sqlstate '22023' then
    null;
  end;
  if v_failed is not null then
    raise exception 'accepted %', v_failed;
  end if;
  if (select count(*) from better_supabase.invoice_lines where parent_id = v_invoice) <> 1 then
    raise exception 'a refused call wrote invoice lines';
  end if;

  v_result := better_supabase.invoice_task_materials(v_invoice, v_task, null);
  if jsonb_array_length(v_result -> 'lines') <> 2
    or (v_result -> 'invoice' ->> 'subtotal')::bigint <> 3650
    or (v_result -> 'invoice' ->> 'tax_total')::bigint <> 539
    or (v_result -> 'invoice' ->> 'total')::bigint <> 4189 then
    raise exception 'billed %', v_result;
  end if;
  if (select invoice_ref from better_supabase.task_material_lines where id = v_a)
      <> (select l ->> 'invoiceLineId' from jsonb_array_elements(v_result -> 'lines') l where l ->> 'materialLineId' = v_a::text)
    or (select invoiced_at from better_supabase.task_material_lines where id = v_c) is not null then
    raise exception 'marks %', v_result;
  end if;
  if not exists (select 1 from better_supabase.invoice_lines
      where parent_id = v_invoice and position = 2 and description = 'Pump' and quantity = 2 and unit_amount = 1250
        and tax_rate_bps = 2100 and unit_cost = 800 and unit = 'pc' and id::text = (select invoice_ref from better_supabase.task_material_lines where id = v_a)) then
    raise exception 'lines %', (select jsonb_agg(l) from better_supabase.invoice_lines l where parent_id = v_invoice);
  end if;

  -- An invoiced line is refused, and nothing is left to bill.
  begin
    perform better_supabase.invoice_task_materials(v_invoice, v_task, array[v_b]);
    v_failed := 'an invoiced line';
  exception when sqlstate '22023' then
    null;
  end;
  begin
    perform better_supabase.invoice_task_materials(v_invoice, v_task, null);
    v_failed := 'a work item with nothing left to bill';
  exception when sqlstate '22023' then
    null;
  end;
  if v_failed is not null then
    raise exception 'accepted %', v_failed;
  end if;

  -- A member of one organization reaches neither the other's invoice nor its work item.
  ${AS_MEMBER}
  begin
    perform better_supabase.invoice_task_materials(v_other_invoice, v_foreign, null);
    v_failed := 'an invoice of another organization';
  exception when sqlstate 'P0002' then
    null;
  end;
  begin
    perform better_supabase.invoice_task_materials(v_invoice, v_foreign, null);
    v_failed := 'a work item of another organization, as a member';
  exception when sqlstate '22023' then
    null;
  end;
  reset role;
  ${SERVICE}
  if v_failed is not null then
    raise exception 'accepted %', v_failed;
  end if;

  -- An issued invoice takes no more lines.
  perform better_supabase.upsert_task_material_line(v_task, null, '{"description": "Late", "quantity": 1, "unitAmount": 10}');
  perform better_supabase.issue_invoice(v_invoice, current_date);
  begin
    perform better_supabase.invoice_task_materials(v_invoice, v_task, null);
    v_failed := 'an issued invoice';
  exception when sqlstate '55000' then
    null;
  end;
  if v_failed is not null then
    raise exception 'accepted %', v_failed;
  end if;
end;
$$;`),
      ).resolves.toBeUndefined();
    },
  );
});

const KIND: AnyBlocksConfig = {
  invoices: { columns: { lines: { discountKind: "discount_kind" } } },
};

const kindFiles = renderBlocks(["invoices"], { modules: KIND });

describe("the opt-in discount kind of invoice lines", () => {
  it("adds the column only when the config maps it", () => {
    expect(render()).not.toContain('"discount_kind"');
    expect(
      kindFiles
        .filter((file) => file.module === "invoices")
        .map((file) => file.contents)
        .join("\n"),
    ).toContain('"invoice_lines" add column "discount_kind" text');
  });

  it("writes and returns the kind", { timeout: 60_000 }, async () => {
    await expect(
      run(
        `do $$
declare
  v_invoice jsonb;
begin
  ${SERVICE}
  v_invoice := better_supabase.create_invoice('${TENANT}', '{"title": "Kinds", "currency": "EUR"}',
    '[{"description": "Off", "quantity": 1, "unitAmount": "1000", "discountAmount": "100", "discountKind": "fixed"}, {"description": "Plain", "quantity": 1, "unitAmount": "500"}]');
  v_invoice := better_supabase.get_invoice((v_invoice ->> 'id')::uuid);
  if v_invoice -> 'lines' -> 0 ->> 'discountKind' <> 'fixed' or v_invoice -> 'lines' -> 1 -> 'discountKind' <> 'null'::jsonb
    or (v_invoice ->> 'subtotal')::bigint <> 1400 then
    raise exception 'kinds %', v_invoice;
  end if;
end;
$$;`,
        kindFiles,
      ),
    ).resolves.toBeUndefined();
  });
});
