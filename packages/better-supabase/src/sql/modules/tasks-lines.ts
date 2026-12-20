import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";
import type { TaskNames } from "./tasks-functions.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { RANK_KEY_PATTERN, rankAfter } from "../rank-sql.ts";
import { orShared } from "../scope.ts";
import { fail, userGrant } from "../shared.ts";
import { lockModuleTable } from "./over-app.ts";

/**
 * Ordered specification lines and material lines on a work item, plus the
 * optional `estimated_minutes` column the items table maps like its estimate.
 */
export function taskLinesSql(ctx: BlockSqlContext, n: TaskNames): string {
  if (!ctx.manages) {
    return "";
  }

  const { fn, t, c } = n;
  const w = (column: string): string => c("items", column);
  const spec = ctx.hasTable("specification");
  const materials = ctx.hasTable("materials");

  if (!spec && !materials) {
    return "";
  }

  // A write share lets a member change the item without the role; it never
  // reaches the delete functions.
  const editable = (alias: string): string =>
    `(${n.service} or ${ctx.scope.can(`${alias}.${w("tenant")}`, n.write)}${orShared(ctx.scope.shared(`${alias}.${w("tenant")}`, sqlString(n.type), `${alias}.${w("id")}`, "write"))})`;

  const readable = (alias: string): string =>
    `(${n.service} or ${ctx.scope.can(`${alias}.${w("tenant")}`, n.read)})`;

  const missing = fail("TASK_NOT_FOUND", "work item not found", "P0002");

  const table = (
    logical: "specification" | "materials",
    body: string,
  ): string => {
    if (!ctx.hasTable(logical)) {
      return "";
    }

    const name = ctx.tableName(logical).name;
    const k = (column: string): string => c(logical, column);

    return `
create table if not exists ${t(logical)} (
  ${k("id")} uuid primary key default gen_random_uuid(),
  ${k("tenant")} ${ctx.idType} not null,
  ${k("item")} uuid not null references ${t("items")} (${w("id")}) on delete cascade,
  ${body}
  ${k("rank")} text collate "C" not null check (${k("rank")} ~ ${RANK_KEY_PATTERN}),
  ${k("createdAt")} timestamptz not null default now()
);
create index if not exists ${sqlIdent(`bsb_${name}_item_idx`)} on ${t(logical)} (${k("item")}, ${k("rank")});
${logical === "materials" && ctx.has("materials", "variant") ? `create index if not exists ${sqlIdent(`bsb_${name}_variant_idx`)} on ${t(logical)} (${k("variant")}) where ${k("variant")} is not null;\n` : ""}${lockModuleTable(ctx, logical, { read: true })}
${renderPolicy(
  makePolicy({
    table: t(logical),
    name: sqlIdent(`bsb_${name}_read`),
    command: "select",
    roles: ["authenticated"],
    using: ctx.scope.check(k("tenant"), n.read),
  }),
  { target: t(logical) },
)}
`;
  };

  const variant = (): string => {
    if (!ctx.has("materials", "variant")) {
      return "";
    }

    const column = c("materials", "variant");

    const catalog =
      ctx.installed("catalog") && ctx.of("catalog").mode !== "custom"
        ? ctx.of("catalog")
        : undefined;

    const reference =
      catalog?.hasTable("variants") === true
        ? ` references ${catalog.table("variants")} (${catalog.col("variants", "id")}) on delete set null`
        : "";

    return `${column} uuid${reference},\n  `;
  };

  const specification = spec
    ? table(
        "specification",
        `${c("specification", "description")} text not null check (char_length(${c("specification", "description")}) between 1 and 500),
  ${c("specification", "quantity")} numeric(12, 3) check (${c("specification", "quantity")} >= 0),
  ${c("specification", "unit")} text check (char_length(${c("specification", "unit")}) between 1 and 30),
  ${c("specification", "estimate")} numeric(10, 2) check (${c("specification", "estimate")} >= 0),`,
      )
    : "";

  // A priced column of the materials table, when the app keeps it.
  const has = (logical: string): boolean =>
    materials && ctx.has("materials", logical);

  const m = (logical: string): string => c("materials", logical);

  // A priced column's definition, when the app keeps the column.
  const priced = (
    logical: string,
    definition: (column: string) => string,
  ): readonly string[] =>
    has(logical) ? [`${m(logical)} ${definition(m(logical))}`] : [];

  const material = materials
    ? table(
        "materials",
        `${variant()}${[
          ...priced(
            "description",
            (column) => `text check (char_length(${column}) between 1 and 500)`,
          ),
          `${m("quantity")} numeric(12, 3) not null check (${m("quantity")} >= 0)`,
          `${m("unit")} text check (char_length(${m("unit")}) between 1 and 30)`,
          ...priced("unitAmount", (column) => `bigint check (${column} >= 0)`),
          ...priced("unitCost", (column) => `bigint check (${column} >= 0)`),
          ...priced(
            "taxRateBps",
            (column) => `integer check (${column} between 0 and 10000)`,
          ),
          ...priced("billable", () => "boolean not null default true"),
          ...priced("invoicedAt", () => "timestamptz"),
          ...priced(
            "invoiceRef",
            (column) => `text check (char_length(${column}) between 1 and 200)`,
          ),
        ].join(",\n  ")},`,
      )
    : "";

  const save = (
    logical: "specification" | "materials",
    functionName: string,
    lineName: string,
    columns: readonly string[],
    values: readonly string[],
    sets: readonly string[],
    guard = "",
  ): string => {
    if (!ctx.hasTable(logical)) {
      return "";
    }

    const k = (column: string): string => c(logical, column);
    const listed = columns.map((column) => k(column)).join(", ");

    return `
-- Adds a ${logical} line (the line id null) or changes one. A new line
-- without a rank goes after the last one. Needs tasks.write.
create or replace function ${fn(functionName)}(task uuid, ${lineName} uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${t("items")};
  v_id uuid := ${functionName}.${lineName};
  v_last text;
  v_line ${t(logical)};
begin
  if jsonb_typeof(${functionName}.attrs) is distinct from 'object' then
    ${fail("TASK_LINE_INVALID", "input must be an object", "22023")}
  end if;
  select * into v_row from ${t("items")} x
  where x.${w("id")} = ${functionName}.task and ${editable("x")} and x.${w("archivedAt")} is null;
  if v_row.${w("id")} is null then
    ${missing}
  end if;
  if v_id is null then
    select max(y.${k("rank")}) into v_last from ${t(logical)} y where y.${k("item")} = v_row.${w("id")};
    insert into ${t(logical)} (${k("tenant")}, ${k("item")}, ${listed}, ${k("rank")})
    values (
      v_row.${w("tenant")},
      v_row.${w("id")},
      ${values.join(",\n      ")},
      coalesce(nullif(${functionName}.attrs ->> 'rank', ''), ${rankAfter("v_last")})
    )
    returning * into v_line;
  else${guard}
    update ${t(logical)} y
    set
      ${sets.join(",\n      ")}
    where y.${k("id")} = v_id and y.${k("item")} = v_row.${w("id")}
    returning * into v_line;
    if v_line.${k("id")} is null then
      ${fail("TASK_LINE_INVALID", "no such line on this work item", "22023")}
    end if;
  end if;
  return jsonb_build_object('id', v_line.${k("id")}, 'taskId', v_line.${k("item")}, 'rank', v_line.${k("rank")});
end;
$$;
${userGrant(`${fn(functionName)}(uuid, uuid, jsonb)`)}
`;
  };

  const list = (
    logical: "specification" | "materials",
    functionName: string,
    object: string,
  ): string => {
    if (!ctx.hasTable(logical)) {
      return "";
    }

    const k = (column: string): string => c(logical, column);

    return `
-- The ${logical} lines of one work item, in rank order. Needs tasks.read.
create or replace function ${fn(functionName)}(task uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(${object} order by y.${k("rank")}, y.${k("id")}), '[]'::jsonb)
  from ${t("items")} x
  join ${t(logical)} y on y.${k("item")} = x.${w("id")}
  where x.${w("id")} = ${functionName}.task and ${readable("x")}
$$;
${userGrant(`${fn(functionName)}(uuid)`)}
`;
  };

  const specObject = spec
    ? `jsonb_build_object('id', y.${c("specification", "id")}, 'taskId', y.${c("specification", "item")}, 'description', y.${c("specification", "description")}, 'quantity', y.${c("specification", "quantity")}, 'unit', y.${c("specification", "unit")}, 'estimate', y.${c("specification", "estimate")}, 'rank', y.${c("specification", "rank")})`
    : "";

  const or = (logical: string): string =>
    has(logical) ? `y.${m(logical)}` : "null";

  const materialObject = materials
    ? `jsonb_build_object(
      'id', y.${m("id")},
      'taskId', y.${m("item")},
      'variantId', y.${m("variant")},
      'description', ${or("description")},
      'quantity', y.${m("quantity")},
      'unit', y.${m("unit")},
      'unitAmount', ${or("unitAmount")},
      'unitCost', ${or("unitCost")},
      'taxRateBps', ${or("taxRateBps")},
      'billable', ${has("billable") ? `y.${m("billable")}` : "true"},
      'invoicedAt', ${or("invoicedAt")},
      'invoiceRef', ${or("invoiceRef")},
      'rank', y.${m("rank")}
    )`
    : "";

  // [logical column, attrs key, value]. billable keeps its default when attrs
  // leaves it out or passes null.
  const pricedKeys = (
    [
      [
        "description",
        "description",
        "nullif(btrim(upsert_task_material_line.attrs ->> 'description'), '')",
      ],
      [
        "unitAmount",
        "unitAmount",
        "nullif(upsert_task_material_line.attrs ->> 'unitAmount', '')::bigint",
      ],
      [
        "unitCost",
        "unitCost",
        "nullif(upsert_task_material_line.attrs ->> 'unitCost', '')::bigint",
      ],
      [
        "taxRateBps",
        "taxRateBps",
        "nullif(upsert_task_material_line.attrs ->> 'taxRateBps', '')::integer",
      ],
      [
        "billable",
        "billable",
        "coalesce(nullif(upsert_task_material_line.attrs ->> 'billable', '')::boolean, true)",
      ],
    ] as const
  ).filter(([logical]) => has(logical));

  return `${specification}${material}
${
  spec
    ? save(
        "specification",
        "upsert_task_specification_line",
        "line_id",
        ["description", "quantity", "unit", "estimate"],
        [
          "nullif(btrim(upsert_task_specification_line.attrs ->> 'description'), '')",
          "nullif(upsert_task_specification_line.attrs ->> 'quantity', '')::numeric",
          "nullif(btrim(upsert_task_specification_line.attrs ->> 'unit'), '')",
          "nullif(upsert_task_specification_line.attrs ->> 'estimate', '')::numeric",
        ],
        [
          `${c("specification", "description")} = coalesce(nullif(btrim(upsert_task_specification_line.attrs ->> 'description'), ''), ${c("specification", "description")})`,
          `${c("specification", "quantity")} = coalesce(nullif(upsert_task_specification_line.attrs ->> 'quantity', '')::numeric, ${c("specification", "quantity")})`,
          `${c("specification", "unit")} = case when upsert_task_specification_line.attrs ? 'unit' then nullif(btrim(upsert_task_specification_line.attrs ->> 'unit'), '') else ${c("specification", "unit")} end`,
          `${c("specification", "estimate")} = case when upsert_task_specification_line.attrs ? 'estimate' then nullif(upsert_task_specification_line.attrs ->> 'estimate', '')::numeric else ${c("specification", "estimate")} end`,
          `${c("specification", "rank")} = coalesce(nullif(upsert_task_specification_line.attrs ->> 'rank', ''), ${c("specification", "rank")})`,
        ],
      )
    : ""
}
${spec ? list("specification", "list_task_specification", specObject) : ""}
${
  materials
    ? save(
        "materials",
        "upsert_task_material_line",
        "line_id",
        [
          "variant",
          "quantity",
          "unit",
          ...pricedKeys.map(([logical]) => logical),
        ],
        [
          "nullif(upsert_task_material_line.attrs ->> 'variantId', '')::uuid",
          "nullif(upsert_task_material_line.attrs ->> 'quantity', '')::numeric",
          "nullif(btrim(upsert_task_material_line.attrs ->> 'unit'), '')",
          ...pricedKeys.map(([, , insert]) => insert),
        ],
        [
          `${m("variant")} = coalesce(nullif(upsert_task_material_line.attrs ->> 'variantId', '')::uuid, ${m("variant")})`,
          `${m("quantity")} = coalesce(nullif(upsert_task_material_line.attrs ->> 'quantity', '')::numeric, ${m("quantity")})`,
          `${m("unit")} = case when upsert_task_material_line.attrs ? 'unit' then nullif(btrim(upsert_task_material_line.attrs ->> 'unit'), '') else ${m("unit")} end`,
          ...pricedKeys.map(
            ([logical, key, insert]) =>
              `${m(logical)} = case when upsert_task_material_line.attrs ? '${key}' then ${insert} else ${m(logical)} end`,
          ),
          `${m("rank")} = coalesce(nullif(upsert_task_material_line.attrs ->> 'rank', ''), ${m("rank")})`,
        ],
        has("invoicedAt")
          ? `
    if exists (select 1 from ${t("materials")} y where y.${m("id")} = v_id and y.${m("item")} = v_row.${w("id")} and y.${m("invoicedAt")} is not null) then
      ${fail("TASK_LINE_INVOICED", "an invoiced material line can't change", "22023")}
    end if;`
          : "",
      )
    : ""
}
${materials ? list("materials", "list_task_materials", materialObject) : ""}${materialBillingSql(ctx, n, { editable, readable, missing })}`;
}

/** The contract entries for the specification and material line functions. */
export function taskLinesContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  return [
    ...(ctx.hasTable("specification")
      ? [
          {
            name: "upsert_task_specification_line",
            args: ["uuid", "uuid", "jsonb"],
            returns: "jsonb",
          },
          { name: "list_task_specification", args: ["uuid"], returns: "jsonb" },
        ]
      : []),
    ...(ctx.hasTable("materials")
      ? [
          {
            name: "upsert_task_material_line",
            args: ["uuid", "uuid", "jsonb"],
            returns: "jsonb",
          },
          { name: "list_task_materials", args: ["uuid"], returns: "jsonb" },
        ]
      : []),
    ...(ctx.hasTable("materials") && ctx.has("materials", "invoicedAt")
      ? [
          {
            name: "mark_task_materials_invoiced",
            args: ["uuid", "uuid[]", "text"],
            returns: "jsonb",
          },
        ]
      : []),
    ...(ctx.hasTable("materials") && ctx.has("materials", "unitAmount")
      ? [{ name: "task_material_totals", args: ["uuid"], returns: "jsonb" }]
      : []),
  ];
}

interface LineChecks {
  readonly editable: (alias: string) => string;
  readonly readable: (alias: string) => string;
  readonly missing: string;
}

/**
 * `mark_task_materials_invoiced` (with `invoicedAt`) and `task_material_totals`
 * (with `unitAmount`): the billing side of priced material lines.
 */
function materialBillingSql(
  ctx: BlockSqlContext,
  n: TaskNames,
  checks: LineChecks,
): string {
  if (!ctx.manages || !ctx.hasTable("materials")) {
    return "";
  }

  const { fn, t, c } = n;
  const w = (column: string): string => c("items", column);
  const m = (column: string): string => c("materials", column);
  const has = (column: string): boolean => ctx.has("materials", column);
  const billable = has("billable") ? `y.${m("billable")}` : "true";

  const mark = has("invoicedAt")
    ? `
-- Marks billable, uninvoiced material lines of a work item as invoiced, with
-- an optional reference such as the invoice line id. Every line must qualify,
-- or none is marked. Needs tasks.write.
create or replace function ${fn("mark_task_materials_invoiced")}(task uuid, line_ids uuid[], invoice_ref text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t("items")};
  v_ids uuid[];
begin
  if mark_task_materials_invoiced.line_ids is null or cardinality(mark_task_materials_invoiced.line_ids) = 0 then
    ${fail("TASK_LINE_INVALID", "pass at least one material line", "22023")}
  end if;
  select * into v_row from ${t("items")} x
  where x.${w("id")} = mark_task_materials_invoiced.task and ${checks.editable("x")} and x.${w("archivedAt")} is null;
  if v_row.${w("id")} is null then
    ${checks.missing}
  end if;
  with marked as (
    update ${t("materials")} y set ${m("invoicedAt")} = now()${has("invoiceRef") ? `, ${m("invoiceRef")} = nullif(btrim(mark_task_materials_invoiced.invoice_ref), '')` : ""}
    where y.${m("item")} = v_row.${w("id")}
      and y.${m("id")} = any (mark_task_materials_invoiced.line_ids)
      and y.${m("invoicedAt")} is null
      and ${billable}
    returning y.${m("id")}
  )
  select coalesce(array_agg(marked.${m("id")} order by marked.${m("id")}), '{}') into v_ids from marked;
  if cardinality(v_ids) <> (select count(distinct u) from unnest(mark_task_materials_invoiced.line_ids) u) then
    ${fail("TASK_LINE_INVALID", "each line must be a billable, uninvoiced material line of this work item", "22023")}
  end if;
  return to_jsonb(v_ids);
end;
$$;
${userGrant(`${fn("mark_task_materials_invoiced")}(uuid, uuid[], text)`)}
`
    : "";

  if (!has("unitAmount")) {
    return mark;
  }

  const net = `round(y.${m("quantity")} * y.${m("unitAmount")})`;

  const tax = has("taxRateBps")
    ? `coalesce(sum(round(${net} * coalesce(y.${m("taxRateBps")}, 0) / 10000.0)), 0)::bigint`
    : "0::bigint";

  const cost = has("unitCost")
    ? `coalesce(sum(round(y.${m("quantity")} * y.${m("unitCost")})), 0)::bigint`
    : "null::bigint";

  const open = has("invoicedAt") ? ` and y.${m("invoicedAt")} is null` : "";

  return `${mark}
-- The priced material lines of one work item, in cents: amount (quantity times
-- unit amount), tax, cost and the billable amount not yet invoiced. Lines
-- without a unit amount count only in lines. Needs tasks.read. It runs as the
-- caller, so the tables' read policies apply as well.
create or replace function ${fn("task_material_totals")}(task uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'lines', count(y.${m("id")}),
    'amount', coalesce(sum(${net}), 0)::bigint,
    'tax', ${tax},
    'cost', ${cost},
    'unbilledAmount', coalesce(sum(${net}) filter (where ${billable}${open}), 0)::bigint
  )
  from ${t("items")} x
  left join ${t("materials")} y on y.${m("item")} = x.${w("id")}
  where x.${w("id")} = task_material_totals.task and ${checks.readable("x")}
  having count(x.${w("id")}) > 0
$$;
${userGrant(`${fn("task_material_totals")}(uuid)`)}
`;
}
