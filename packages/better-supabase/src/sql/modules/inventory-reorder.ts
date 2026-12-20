import type { BlockSqlContext, BlockSqlTableSpec } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { requireTouched } from "../record-guard.ts";
import { ensureCheck, fail, lockTable } from "../shared.ts";
import { subjectTenant } from "../subject-check-sql.ts";
import { registeredSubjects } from "../subject-registry.ts";

/** Column accessors for one logical table. */
const columns =
  (ctx: BlockSqlContext, table: string) =>
  (column: string): string =>
    ctx.col(table, column);

/**
 * The variant-wide reorder settings: one row per variant, compared with the
 * variant's available stock summed over all its locations. The table exists
 * only with `options.reorder: "variant"`.
 */
export const VARIANT_REORDER_TABLE: BlockSqlTableSpec = {
  name: "stock_reorder_settings",
  app: {},
  optionalTable: true,
  omitUnless: { option: "reorder", value: "variant" },
  lifecycle: { tenant: "tenant", export: true },
  columns: {
    tenant: "tenant_id",
    variant: "variant_id",
    reorderPoint: "reorder_point",
    reorderQuantity: "reorder_quantity",
    maxLevel: "max_level",
    reorderSupplierType: "reorder_supplier_type",
    reorderSupplierId: "reorder_supplier_id",
    updatedAt: "updated_at",
  },
  optional: [
    "reorderQuantity",
    "maxLevel",
    "reorderSupplierType",
    "reorderSupplierId",
  ],
};

/** The tables that hold reorder settings. */
type ReorderTable = "levels" | "variantReorder";

/** The three numbers of a reorder setting. */
const REORDER_NUMBERS: ReadonlySet<string> = new Set([
  "reorderPoint",
  "reorderQuantity",
  "maxLevel",
]);

/**
 * Whether `options.reorderChecks` is on: a reorder point needs a reorder
 * quantity or a maximum, and a maximum is at least the reorder point. Off by
 * default, because the setters write one number per call and a point set before
 * its quantity is a valid step on the way.
 */
const reorderChecks = (ctx: BlockSqlContext): boolean =>
  ctx.flag("reorderChecks", false);

/**
 * The two checks of `options.reorderChecks` over table `table`, as SQL over its
 * unqualified columns: `shape` (a point needs a quantity or a maximum) and
 * `max` (the maximum is at least the point). A check is left out when the table
 * lacks its columns.
 */
function reorderTableChecks(
  ctx: BlockSqlContext,
  table: ReorderTable,
): readonly { readonly name: string; readonly expression: string }[] {
  const has = (column: string): boolean => ctx.has(table, column);
  const c = columns(ctx, table);
  const point = c("reorderPoint");

  const ends = ["reorderQuantity", "maxLevel"]
    .filter(has)
    .map((column) => c(column));

  const prefix =
    table === "levels" ? "stock_levels" : ctx.tableName(table).name;

  return [
    ...(ends.length === 0
      ? []
      : [
          {
            name: `bsb_${prefix}_reorder_shape`,
            expression: `${point} is null or ${ends.map((end) => `${end} is not null`).join(" or ")}`,
          },
        ]),
    ...(has("maxLevel")
      ? [
          {
            name: `bsb_${prefix}_reorder_max`,
            expression: `${c("maxLevel")} is null or ${point} is null or ${c("maxLevel")} >= ${point}`,
          },
        ]
      : []),
  ];
}

/**
 * The checks of `options.reorderChecks` on `table`, added not valid so a
 * migration over rows that break them can't fail. The module's data step
 * validates each one when no row breaks it (`reorderValidation`).
 */
export function reorderConstraints(
  ctx: BlockSqlContext,
  table: ReorderTable,
): string {
  if (!reorderChecks(ctx) || !ctx.hasTable(table)) {
    return "";
  }

  return reorderTableChecks(ctx, table)
    .map(
      (check) =>
        `\n${ensureCheck(ctx.table(table), check.name, check.expression, { notValid: true })}`,
    )
    .join("");
}

/**
 * Validates each check of `options.reorderChecks` that is not valid yet, when
 * no row breaks it, and otherwise raises a warning with the number of rows that
 * break it and a query that finds them. A row that breaks one keeps the check
 * unvalidated: new writes to that row, a stock movement included, then fail
 * until its setting is fixed.
 */
export function reorderValidation(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom" || !reorderChecks(ctx)) {
    return "";
  }

  const tables: readonly ReorderTable[] = ["levels", "variantReorder"];

  return tables
    .filter((table) => ctx.hasTable(table))
    .flatMap((table) =>
      reorderTableChecks(ctx, table).map(
        (check) => `do $$
declare
  v_breaking bigint;
begin
  if exists (select 1 from pg_constraint where conrelid = ${sqlString(ctx.table(table))}::regclass
      and conname = ${sqlString(check.name)} and not convalidated) then
    select count(*) into v_breaking from ${ctx.table(table)} where not (${check.expression});
    if v_breaking = 0 then
      alter table ${ctx.table(table)} validate constraint ${check.name};
    else
      raise warning '% rows of % break check %, which stays not valid', v_breaking, ${sqlString(ctx.table(table))}, ${sqlString(check.name)}
        using hint = ${sqlString(`select * from ${ctx.table(table)} where not (${check.expression})`)};
    end if;
  end if;
end;
$$;`,
      ),
    )
    .join("\n");
}

/**
 * PL/pgSQL that refuses a reorder setting the checks of `options.reorderChecks`
 * would refuse, before a `set_reorder_*` function writes it. `set` holds the
 * numbers the call writes; the others are read from the row `where` (over alias
 * `x`) finds, or null without one.
 */
export function reorderSettingCheck(
  ctx: BlockSqlContext,
  table: ReorderTable,
  where: string,
  set: readonly (readonly [string, string])[],
): string {
  if (
    !reorderChecks(ctx) ||
    !set.some(([column]) => REORDER_NUMBERS.has(column))
  ) {
    return "";
  }

  const c = columns(ctx, table);

  const value = (column: string): string => {
    const given = set.find(([name]) => name === column);

    if (given !== undefined) {
      return given[1];
    }

    return ctx.has(table, column)
      ? `(select x.${c(column)} from ${ctx.table(table)} x where ${where})`
      : "null::numeric";
  };

  const point = value("reorderPoint");
  const max = value("maxLevel");

  const ends = ["reorderQuantity", "maxLevel"].filter((column) =>
    ctx.has(table, column),
  );

  const needsEnd =
    ends.length === 0
      ? ""
      : `
  if ${point} is not null and ${ends.map((column) => `${value(column)} is null`).join(" and ")} then
    ${fail("INVENTORY_REORDER_INVALID", "a reorder point needs a reorder quantity or a maximum", "22023")}
  end if;`;

  const order = ctx.has(table, "maxLevel")
    ? `
  if ${max} is not null and ${point} is not null and ${max} < ${point} then
    ${fail("INVENTORY_REORDER_INVALID", "the maximum must be at least the reorder point", "22023")}
  end if;`
    : "";

  return `${needsEnd}${order}`;
}

/**
 * Wraps the upsert `upsert` of a reorder setter so that, with
 * `options.reorderChecks`, an existing row is updated in place first. Postgres
 * checks the row an insert proposes before `on conflict` turns it into an
 * update, and that row holds only the number the call sets, so the shape check
 * would refuse it.
 */
export function reorderUpsert(
  ctx: BlockSqlContext,
  table: ReorderTable,
  where: string,
  set: readonly (readonly [string, string])[],
  upsert: string,
): string {
  if (!reorderChecks(ctx)) {
    return upsert;
  }

  const c = columns(ctx, table);

  return requireTouched(
    `update ${ctx.table(table)} x set ${set.map(([column, value]) => `${c(column)} = ${value}`).join(", ")}, ${c("updatedAt")} = now()
  where ${where};`,
    upsert.trim(),
  );
}

/**
 * PL/pgSQL that refuses a reorder supplier of a type in `config.recordTypes`
 * that names no record of tenant `tenant`. A type outside `config.recordTypes`
 * has no table to check and is stored as given. A foreign key can't span the
 * type and id pair, so this is the setter's check.
 */
export function supplierCheck(
  ctx: BlockSqlContext,
  type: string,
  id: string,
  tenant: string,
): string {
  const types = registeredSubjects(ctx.subjects, ctx.naming)
    .filter((subject) => subject.tenant !== undefined)
    .map((subject) => sqlString(subject.type));

  if (types.length === 0) {
    return "";
  }

  const missing = fail(
    "INVENTORY_SUPPLIER_NOT_FOUND",
    "supplier not found in this organization",
    "P0002",
  );

  const wrappedTypes = Array.from(
    { length: Math.ceil(types.length / 6) },
    (_, i) => types.slice(i * 6, (i + 1) * 6).join(", "),
  ).join(",\n    ");

  // An id that isn't of the record type's key type names no record.
  return `
  if ${type} in (
    ${wrappedTypes}
  ) then
    begin
      if ${subjectTenant(ctx, type, id)} is distinct from ${tenant}::text then
        ${missing}
      end if;
    exception when invalid_text_representation then
      ${missing}
    end;
  end if;`;
}

/** Whether the block keeps variant-wide reorder settings. */
const variantReorder = (ctx: BlockSqlContext): boolean =>
  ctx.hasTable("variantReorder");

/**
 * The variant-wide settings table, in `tables()` of inventory. `quantity` is
 * the quantity type of every stock column.
 */
export function variantReorderTable(
  ctx: BlockSqlContext,
  read: (table: string) => string,
  variants: string,
  quantity: string,
): string {
  if (!variantReorder(ctx)) {
    return "";
  }

  const t = ctx.table("variantReorder");
  const r = columns(ctx, "variantReorder");
  const name = ctx.tableName("variantReorder").name;
  const has = (column: string): boolean => ctx.has("variantReorder", column);

  const optional = [
    has("reorderQuantity")
      ? `\n  ${r("reorderQuantity")} ${quantity} check (${r("reorderQuantity")} > 0),`
      : "",
    has("maxLevel")
      ? `\n  ${r("maxLevel")} ${quantity} check (${r("maxLevel")} > 0),`
      : "",
    has("reorderSupplierType") && has("reorderSupplierId")
      ? `\n  ${r("reorderSupplierType")} text,\n  ${r("reorderSupplierId")} text,\n  check ((${r("reorderSupplierType")} is null) = (${r("reorderSupplierId")} is null)),`
      : "",
  ].join("");

  // The setters upsert on the variant and the reads join one row per variant,
  // so a table of the app's gets the unique key its own primary key would be.
  const key = ctx.appOwned.includes("variantReorder")
    ? `\ncreate unique index if not exists ${name}_variant_key on ${t} (${r("variant")});`
    : "";

  return `
-- A reorder setting per variant across all its locations: the variant is low
-- when its available stock summed over the locations drops to the point.
create table if not exists ${t} (
  ${r("tenant")} ${ctx.idType} not null,
  ${r("variant")} uuid primary key references ${variants},
  ${r("reorderPoint")} ${quantity} check (${r("reorderPoint")} >= 0),${optional}
  ${r("updatedAt")} timestamptz not null default now()
);
create index if not exists ${name}_tenant_idx on ${t} (${r("tenant")}, ${r("variant")});${key}${reorderConstraints(ctx, "variantReorder")}
${lockTable(t, { read: true })}
${read("variantReorder")}
`;
}

/**
 * The branch of a `set_reorder_*` function that writes the variant-wide setting
 * when `location` is null. `guard` checks the manage permission. Empty without
 * the table, or when the app's table lacks one of the columns, so a null
 * location then fails as before.
 */
export function variantReorderBranch(
  ctx: BlockSqlContext,
  guard: (tenant: string) => string,
  name: string,
  check: string,
  set: readonly (readonly [string, string])[],
): string {
  if (
    !variantReorder(ctx) ||
    !set.every(([column]) => ctx.has("variantReorder", column))
  ) {
    return "";
  }

  const catalog = ctx.of("catalog");
  const v = columns(catalog, "variants");
  const r = columns(ctx, "variantReorder");
  const cols = set.map(([column]) => r(column));

  return `if ${name}.location is null then
    select cv.${v("tenant")} into v_tenant from ${catalog.table("variants")} cv where cv.${v("id")} = ${name}.variant;
    if v_tenant is null then
      ${fail("INVENTORY_VARIANT_NOT_FOUND", "variant not found", "P0002")}
    end if;
    ${guard("v_tenant")}
    ${check}${reorderSettingCheck(ctx, "variantReorder", `x.${r("variant")} = ${name}.variant`, set)}
    ${reorderUpsert(
      ctx,
      "variantReorder",
      `x.${r("variant")} = ${name}.variant`,
      set,
      `insert into ${ctx.table("variantReorder")} as x (${r("tenant")}, ${r("variant")}, ${cols.join(", ")})
    values (v_tenant, ${name}.variant, ${set.map(([, value]) => value).join(", ")})
    on conflict (${r("variant")}) do update
      set ${cols.map((column) => `${column} = excluded.${column}`).join(", ")}, ${r("updatedAt")} = now();`,
    )}
    return true;
  end if;
  `;
}

/** A variant's available stock summed over its locations, as a subquery. */
function variantTotal(
  ctx: BlockSqlContext,
  tenant: string,
  variant: string,
): string {
  const lv = columns(ctx, "levels");

  return `(select coalesce(sum(y.${lv("available")}), 0) from ${ctx.table("levels")} y where y.${lv("tenant")} = ${tenant} and y.${lv("variant")} = ${variant})`;
}

/**
 * Records `stock.reorder_point_reached` without a location when a change at one
 * level takes the variant's summed available stock to its variant-wide point.
 * `before` and `after` are the changed level's available stock. Best effort: a
 * concurrent change at another location is not in the sum (ADR 1324).
 */
export function variantThreshold(
  ctx: BlockSqlContext,
  values: {
    readonly tenant: string;
    readonly variant: string;
    readonly before: string;
    readonly after: string;
  },
): string {
  if (!variantReorder(ctx)) {
    return "";
  }

  const r = columns(ctx, "variantReorder");
  const total = variantTotal(ctx, values.tenant, values.variant);
  const point = `(select z.${r("reorderPoint")} from ${ctx.table("variantReorder")} z where z.${r("variant")} = ${values.variant})`;

  const record = ctx.record({
    type: "stock.reorder_point_reached",
    payload: `jsonb_strip_nulls(jsonb_build_object('organizationId', ${values.tenant}, 'subjectType', 'product_variant', 'subjectId', ${values.variant}::text, 'variantId', ${values.variant}, 'locationId', null::uuid, 'available', ${total}::text, 'reorderPoint', ${point}::text))`,
    subject: `'stock-levels/' || ${values.variant}::text`,
    tenant: values.tenant,
    audit: false,
  });

  if (record.trim() === "") {
    return "";
  }

  return `
  if exists (select 1 from ${ctx.table("variantReorder")} z where z.${r("variant")} = ${values.variant}
    and z.${r("reorderPoint")} is not null and ${total} <= z.${r("reorderPoint")}
    and ${total} - (${values.after}) + (${values.before}) > z.${r("reorderPoint")}) then
    ${record}
  end if;`;
}

/**
 * The reorder fields of a variant row from the variant-wide setting `r` and the
 * summed stock `t` (`available`, `incoming`): the setting, what to order while
 * the variant is low and its status. Without the table every setting is null
 * and the status follows the stock alone.
 */
export function variantReorderJson(ctx: BlockSqlContext): string {
  const on = variantReorder(ctx);

  if (!on) {
    return `'reorderPoint', null, 'reorderQuantity', null, 'maxLevel', null,
    'supplierType', null, 'supplierId', null, 'suggestedQuantity', null,
    'status', case when t.available <= 0 then 'out' else 'in_stock' end`;
  }

  const r = columns(ctx, "variantReorder");

  const col = (column: string, type: string): string =>
    ctx.has("variantReorder", column) ? `r.${r(column)}` : `null::${type}`;

  const point = col("reorderPoint", "numeric");
  const max = col("maxLevel", "numeric");
  const quantity = col("reorderQuantity", "numeric");
  const low = `${point} is not null and t.available <= ${point}`;

  return `'reorderPoint', ${point}::text, 'reorderQuantity', ${quantity}::text, 'maxLevel', ${max}::text,
    'supplierType', ${col("reorderSupplierType", "text")}, 'supplierId', ${col("reorderSupplierId", "text")},
    'suggestedQuantity', (case when ${low} then case when ${max} is not null then greatest(${max} - t.available - t.incoming, 0) else ${quantity} end end)::text,
    'status', case when t.available <= 0 then 'out' when ${low} then 'low' else 'in_stock' end`;
}

/**
 * The join that gives `variantReorderJson` its `r` for the catalog variant
 * `id`; empty without the table.
 */
export function variantReorderJoin(ctx: BlockSqlContext, id: string): string {
  return variantReorder(ctx)
    ? ` left join ${ctx.table("variantReorder")} r on r.${columns(ctx, "variantReorder")("variant")} = ${id}`
    : "";
}
