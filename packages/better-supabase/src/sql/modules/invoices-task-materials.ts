import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";
import type { InvoiceNames } from "./invoices-names.ts";

import { declared, lineRateValue } from "../line-items-sql.ts";
import { fail, userGrant } from "../shared.ts";

/** The invoice helpers `invoice_task_materials` shares with the other functions. */
export interface TaskMaterialKit {
  readonly load: (
    target: string,
    id: string,
    permission: string,
    verb: string,
  ) => string;
  readonly st: (
    value: string,
    labels: readonly string[],
    negate?: boolean,
  ) => string;
  readonly kd: (
    value: string,
    labels: readonly string[],
    negate?: boolean,
  ) => string;
  readonly row: (alias: string) => string;
  readonly record: (type: string, alias: string) => string;
}

/**
 * The tasks module whose material lines an invoice can bill: installed, managed
 * by the block, with priced material lines that record when they were invoiced.
 * `undefined` otherwise.
 */
function billedTasks(ctx: BlockSqlContext): BlockSqlContext | undefined {
  if (!ctx.installed("tasks")) {
    return undefined;
  }

  const tasks = ctx.of("tasks");

  return tasks.manages &&
    tasks.hasTable("materials") &&
    tasks.has("materials", "unitAmount") &&
    tasks.has("materials", "invoicedAt") &&
    tasks.has("materials", "invoiceRef")
    ? tasks
    : undefined;
}

/** The contract entry of `invoice_task_materials`, when it renders. */
export function taskMaterialsContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  return billedTasks(ctx) === undefined
    ? []
    : [
        {
          name: "invoice_task_materials",
          args: ["uuid", "uuid", "uuid[]"],
          returns: "jsonb",
        },
      ];
}

/**
 * `invoice_task_materials`: copies a work item's billable, uninvoiced, priced
 * material lines onto a draft sales invoice and marks each one invoiced with
 * the id of its invoice line, all or nothing. It renders in the invoices module
 * only when the tasks block is installed with priced materials, and marks the
 * lines through the tasks module's own `mark_task_materials_invoiced`, so the
 * caller needs the tasks write permission on the work item as well.
 */
export function invoiceTaskMaterials(
  ctx: BlockSqlContext,
  n: InvoiceNames,
  k: TaskMaterialKit,
): string {
  const tasks = billedTasks(ctx);

  if (tasks === undefined) {
    return "";
  }

  const { fn, t } = n;
  const i = (column: string): string => n.c("invoices", column);
  const l = (column: string): string => n.c("lines", column);
  const w = (column: string): string => tasks.col("items", column);
  const m = (column: string): string => tasks.col("materials", column);

  const both = (column: string): boolean =>
    declared(ctx, "lines", column) && tasks.has("materials", column);

  const billable = tasks.has("materials", "billable")
    ? ` and y.${m("billable")}`
    : "";

  const description = tasks.has("materials", "description")
    ? `coalesce(nullif(btrim(v_material.${m("description")}), ''), 'Material')`
    : "'Material'";

  // [invoice line column, value from the material line], for the columns
  // both tables have. The values are built lazily, so a column either side
  // maps to null is never named.
  const copied = (
    [
      [
        "taxRateBps",
        () =>
          lineRateValue(
            ctx,
            "lines",
            "taxRateBps",
            `coalesce(v_material.${m("taxRateBps")}, 0)`,
          ),
      ],
      ["unitCost", () => `v_material.${m("unitCost")}`],
      ["unit", () => `v_material.${m("unit")}`],
    ] as const
  ).filter(([column]) => both(column));

  const columns = copied.map(([column]) => `, ${l(column)}`).join("");
  const values = copied.map(([, value]) => `, ${value()}`).join("");

  const sales = ctx.has("invoices", "direction")
    ? ` or v_row.${i("direction")} <> 'sales'`
    : "";

  const archived = tasks.has("items", "archivedAt")
    ? ` and x.${w("archivedAt")} is null`
    : "";

  const name = "invoice_task_materials";

  return `
-- Bills a work item's materials on a draft sales invoice: each billable,
-- uninvoiced material line with a unit amount and a positive quantity (or
-- only those in line_ids) becomes an invoice line in the invoice's currency,
-- and is marked invoiced with that line's id as its invoice_ref. Every line
-- must qualify, or nothing changes. Needs the invoices update permission on
-- the invoice and the tasks write permission on the work item, which must be
-- in the invoice's organization. Returns the invoice and the pairs of
-- { materialLineId, invoiceLineId }.
create or replace function ${fn(name)}(invoice uuid, task uuid, line_ids uuid[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("invoices")};
  v_material record;
  v_position integer;
  v_line uuid;
  v_pairs jsonb := '[]'::jsonb;
begin
  ${k.load("v_row", `${name}.invoice`, n.update, "edit")}
  if ${k.st(`v_row.${i("status")}`, ["draft"], true)} then
    ${fail("INVOICE_NOT_DRAFT", "only a draft changes", "55000")}
  end if;
  if ${k.kd(`v_row.${i("kind")}`, ["invoice"], true)}${sales} then
    ${fail("INVOICE_MATERIALS_INVALID", "materials are billed on a sales invoice", "22023")}
  end if;
  if not exists (select 1 from ${tasks.table("items")} x
    where x.${w("id")} = ${name}.task and x.${w("tenant")} = v_row.${i("tenant")}${archived}) then
    ${fail("INVOICE_MATERIALS_INVALID", "no such work item in this invoice's organization", "22023")}
  end if;
  if ${name}.line_ids is not null and (cardinality(${name}.line_ids) = 0
    or exists (select 1 from unnest(${name}.line_ids) u(id) where not exists (
      select 1 from ${tasks.table("materials")} y
      where y.${m("id")} = u.id and y.${m("item")} = ${name}.task and y.${m("invoicedAt")} is null${billable}
        and y.${m("unitAmount")} is not null and y.${m("quantity")} > 0))) then
    ${fail("INVOICE_MATERIALS_INVALID", "each line must be a billable, uninvoiced, priced material line of this work item", "22023")}
  end if;
  select coalesce(max(z.${l("position")}), 0) into v_position from ${t("lines")} z where z.${l("parent")} = v_row.${i("id")};
  for v_material in
    select y.* from ${tasks.table("materials")} y
    where y.${m("item")} = ${name}.task and y.${m("invoicedAt")} is null${billable}
      and y.${m("unitAmount")} is not null and y.${m("quantity")} > 0
      and (${name}.line_ids is null or y.${m("id")} = any (${name}.line_ids))
    order by y.${m("rank")}, y.${m("id")}
    for update of y
  loop
    v_position := v_position + 1;
    insert into ${t("lines")} (${l("tenant")}, ${l("parent")}, ${l("description")}, ${l("quantity")}, ${l("unitAmount")}${columns}, ${l("position")})
    values (v_row.${i("tenant")}, v_row.${i("id")}, ${description}, v_material.${m("quantity")}, v_material.${m("unitAmount")}${values}, v_position)
    returning ${l("id")} into v_line;
    perform ${tasks.fn("mark_task_materials_invoiced")}(${name}.task, array[v_material.${m("id")}], v_line::text);
    v_pairs := v_pairs || jsonb_build_array(jsonb_build_object('materialLineId', v_material.${m("id")}, 'invoiceLineId', v_line));
  end loop;
  if jsonb_array_length(v_pairs) = 0 then
    ${fail("INVOICE_MATERIALS_INVALID", "the work item has no billable, uninvoiced, priced material lines", "22023")}
  end if;
  update ${t("invoices")} x set ${i("updatedAt")} = now() where x.${i("id")} = v_row.${i("id")} returning * into v_row;
  ${k.record("invoice.updated", "v_row")}
  return jsonb_build_object('invoice', (select ${k.row("x")} from ${t("invoices")} x where x.${i("id")} = v_row.${i("id")}), 'lines', v_pairs);
end;
$$;
${userGrant(`${fn(name)}(uuid, uuid, uuid[])`)}
`;
}
