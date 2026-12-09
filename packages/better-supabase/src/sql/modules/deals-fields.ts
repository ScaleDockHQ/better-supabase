import type { BlockSqlContext } from "../context.ts";

interface Field {
  /** The camelCase field a change names. */
  readonly field: string;
  /** The `set` list for value `v` (the change's `value`, jsonb). */
  readonly set: (v: string) => string;
}

/**
 * Every field `update_deals` writes, keyed by its camelCase name, of the
 * columns the deals table has.
 */
export function fields(
  ctx: BlockSqlContext,
  d: (column: string) => string,
): readonly Field[] {
  const text = (column: string) => (v: string) =>
    `${d(column)} = nullif(trim(${v} #>> '{}'), '')`;

  const typed = (column: string) => (v: string) =>
    `${d(column)} = ${ctx.cast("deals", column, `nullif(trim(${v} #>> '{}'), '')`)}`;

  const cast = (column: string, type: string) => (v: string) =>
    `${d(column)} = (${v} #>> '{}')::${type}`;

  const all: readonly (Field & { readonly columns: readonly string[] })[] = [
    {
      field: "name",
      columns: ["name"],
      set: (v) => `${d("name")} = trim(${v} #>> '{}')`,
    },
    { field: "motion", columns: ["motion"], set: text("motion") },
    { field: "priority", columns: ["priority"], set: text("priority") },
    { field: "ownerId", columns: ["owner"], set: cast("owner", "uuid") },
    { field: "product", columns: ["product"], set: text("product") },
    { field: "seats", columns: ["seats"], set: cast("seats", "integer") },
    { field: "amount", columns: ["amount"], set: cast("amount", "bigint") },
    {
      field: "existingAmount",
      columns: ["existingAmount"],
      set: cast("existingAmount", "bigint"),
    },
    {
      field: "currency",
      columns: ["currency"],
      set: (v) => `${d("currency")} = upper(${v} #>> '{}')`,
    },
    {
      field: "valuePeriod",
      columns: ["valuePeriod"],
      set: typed("valuePeriod"),
    },
    {
      field: "amountSource",
      columns: ["amountSource"],
      set: typed("amountSource"),
    },
    { field: "stageId", columns: ["stage"], set: cast("stage", "uuid") },
    {
      field: "probability",
      columns: ["probability"],
      set: cast("probability", "smallint"),
    },
    { field: "forecast", columns: ["forecast"], set: typed("forecast") },
    { field: "closeOn", columns: ["closeOn"], set: cast("closeOn", "date") },
    { field: "nextStep", columns: ["nextStep"], set: text("nextStep") },
    {
      field: "nextAt",
      columns: ["nextAt"],
      set: cast("nextAt", "timestamptz"),
    },
    { field: "nextKind", columns: ["nextKind"], set: text("nextKind") },
    {
      field: "flags",
      columns: ["flags"],
      set: (v) =>
        `${d("flags")} = coalesce(array(select jsonb_array_elements_text(case jsonb_typeof(${v}) when 'array' then ${v} else '[]' end)), '{}')`,
    },
    { field: "source", columns: ["source"], set: text("source") },
    { field: "note", columns: ["note"], set: text("note") },
    { field: "lostReason", columns: ["lostReason"], set: text("lostReason") },
    {
      field: "company",
      columns: ["companyType", "companyId"],
      set: (v) =>
        `${d("companyType")} = ${v} ->> 'type', ${d("companyId")} = ${v} ->> 'id'`,
    },
  ];

  return all.filter((field) =>
    field.columns.every((column) => ctx.has("deals", column)),
  );
}
