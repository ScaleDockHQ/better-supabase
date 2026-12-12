import { FILTER_OPERATORS } from "../list/filter-query.ts";
import { isRecord } from "./guards.ts";

/** The value types a report column declares. */
export const REPORT_COLUMN_TYPES = [
  "text",
  "number",
  "boolean",
  "date",
  "timestamp",
] as const;

export type ReportColumnType = (typeof REPORT_COLUMN_TYPES)[number];

/** How a date or timestamp grouping is cut into buckets. */
export const REPORT_BUCKETS = [
  "day",
  "week",
  "month",
  "quarter",
  "year",
] as const;

export type ReportBucket = (typeof REPORT_BUCKETS)[number];

/** What a measure computes over the rows of a group. */
export const REPORT_AGGREGATES = [
  "count",
  "count_distinct",
  "sum",
  "avg",
  "min",
  "max",
] as const;

export type ReportAggregate = (typeof REPORT_AGGREGATES)[number];

/** The most groupings (rows plus columns) one definition has. */
export const REPORT_MAX_GROUPINGS = 4;

/** The most measures one definition has. */
export const REPORT_MAX_MEASURES = 8;

/** The most nodes (groups and rules) one filter tree has. */
export const REPORT_MAX_FILTER_NODES = 100;

/** How deep a filter tree nests. */
export const REPORT_MAX_FILTER_DEPTH = 6;

/** The most cells one run returns, whatever the definition's `limit` says. */
export const REPORT_MAX_LIMIT = 10_000;

/** The cells a run returns when the definition sets no `limit`. */
export const REPORT_DEFAULT_LIMIT = 1000;

/** One column a report can group, filter or measure. */
export interface ReportEntityColumn {
  readonly type: ReportColumnType;
  readonly label?: string;
}

/** A literal every row of an entity meets, such as `deleted_at: null`. */
export type ReportWhereValue = string | number | boolean | null;

/**
 * A table reports can run over (`defineReportEntity`). Only the columns listed
 * here can appear in a definition, so a stored or assistant-written definition
 * never reaches a column the app did not open up. The SQL module reads the same
 * entities from `blocks.reports.options.entities`.
 */
export interface ReportEntity<
  K extends string = string,
  C extends string = string,
> {
  /** Lowercase letters, digits and underscores. */
  readonly key: K;
  /** `schema.table`, or a table in `public`. */
  readonly table: string;
  /** The tenant column. Default `organization_id`. */
  readonly tenant?: string;
  readonly label?: string;
  /**
   * A permission key a caller needs in the tenant, on top of `reports.read`.
   * Row level security on the table still decides the rows.
   */
  readonly permission?: string;
  /** The IANA time zone buckets start in. Default `UTC`. */
  readonly tz?: string;
  /** The columns a definition may use, by name. */
  readonly columns: Readonly<Record<C, ReportEntityColumn | ReportColumnType>>;
  /** Column equalities every row meets. */
  readonly where?: Readonly<Record<string, ReportWhereValue>>;
  /**
   * Counts rows of a subject table whose `deletedAt` column is set. By default
   * the SQL module adds `deletedAt is null` unless `where` names that column.
   */
  readonly includeDeleted?: boolean;
}

/** A filter tree node, in the shape the list filters and saved views use. */
export interface ReportFilterNode {
  readonly type: "group" | "rule";
  readonly combinator?: "and" | "or";
  readonly rules?: readonly ReportFilterNode[];
  /** A rule's column, as a one-item path. */
  readonly path?: readonly string[];
  readonly operator?: string;
  readonly value?: unknown;
  readonly negated?: boolean;
  readonly id?: string;
}

export interface ReportGrouping {
  readonly field: string;
  /** For a date or timestamp column. */
  readonly bucket?: ReportBucket;
  readonly label?: string;
}

export interface ReportMeasure {
  /** The key the value comes back under. Default `count` or `<field>_<agg>`. */
  readonly key?: string;
  /** Absent for `count`. */
  readonly field?: string;
  readonly agg: ReportAggregate;
  readonly label?: string;
}

export interface ReportSort {
  /** A grouping key or a measure key. */
  readonly by: string;
  readonly dir?: "asc" | "desc";
}

/** What a stored report holds: plain JSON an assistant can write. */
export interface ReportDefinition {
  readonly entity: string;
  readonly filter?: ReportFilterNode;
  /** Groupings down the side of a pivot. */
  readonly rows?: readonly ReportGrouping[];
  /** Groupings across the top of a pivot. */
  readonly columns?: readonly ReportGrouping[];
  readonly measures: readonly ReportMeasure[];
  readonly sort?: readonly ReportSort[];
  /** At most `REPORT_MAX_LIMIT`; default `REPORT_DEFAULT_LIMIT`. */
  readonly limit?: number;
}

export interface ReportIssue {
  /** Where in the definition, such as `measures[0].field`. */
  readonly path: string;
  readonly message: string;
}

export type ReportCheck =
  | { readonly ok: true; readonly definition: ReportDefinition }
  | { readonly ok: false; readonly issues: readonly ReportIssue[] };

const KEY = /^[a-z][a-z0-9_]{0,62}$/;
const COLUMN = /^[a-z_][a-z0-9_]{0,62}$/;
const TABLE = /^(?:[a-z_][a-z0-9_]{0,62}\.)?[a-z_][a-z0-9_]{0,62}$/;
const PERMISSION = /^[a-z][a-z0-9_.*-]{0,127}$/;

/** The operators a filter rule may use on a column type. */
export const REPORT_OPERATORS: Readonly<
  Record<ReportColumnType, readonly string[]>
> = {
  text: [
    ...FILTER_OPERATORS.text.map((operator) => operator.value),
    "is_any_of",
    "is_none_of",
  ],
  number: FILTER_OPERATORS.number.map((operator) => operator.value),
  boolean: FILTER_OPERATORS.boolean.map((operator) => operator.value),
  date: FILTER_OPERATORS.date.map((operator) => operator.value),
  timestamp: FILTER_OPERATORS.date.map((operator) => operator.value),
};

/** The operators that take no value, one value, a list or a range. */
export const REPORT_OPERATOR_ARITY: Readonly<
  Record<string, "none" | "one" | "many" | "range">
> = Object.fromEntries(
  [
    ...FILTER_OPERATORS.text,
    ...FILTER_OPERATORS.number,
    ...FILTER_OPERATORS.date,
    ...FILTER_OPERATORS.boolean,
    ...FILTER_OPERATORS.select,
  ].map((operator) => [operator.value, operator.arity] as const),
);

/** Which aggregates a column type allows. */
export const REPORT_AGGREGATES_BY_TYPE: Readonly<
  Record<ReportColumnType, readonly ReportAggregate[]>
> = {
  text: ["count_distinct", "min", "max"],
  number: ["count_distinct", "sum", "avg", "min", "max"],
  boolean: ["count_distinct"],
  date: ["count_distinct", "min", "max"],
  timestamp: ["count_distinct", "min", "max"],
};

/** Whether a column type is cut into buckets. */
export const isDateType = (type: ReportColumnType): boolean =>
  type === "date" || type === "timestamp";

/** `{ type }` for a bare type name. */
export function columnOf(
  value: ReportEntityColumn | ReportColumnType,
): ReportEntityColumn {
  return typeof value === "string" ? { type: value } : value;
}

function checkColumnName(where: string, value: unknown): string {
  if (typeof value !== "string" || !COLUMN.test(value)) {
    throw new TypeError(`${where} must be a column name`);
  }

  return value;
}

function checkTimeZone(where: string, value: unknown): void {
  if (typeof value !== "string" || value.length === 0) {
    throw new TypeError(`${where} must be an IANA time zone such as UTC`);
  }

  try {
    Intl.DateTimeFormat("en", { timeZone: value }).resolvedOptions();
  } catch {
    throw new TypeError(`${where}: "${value}" is not an IANA time zone`);
  }
}

function checkColumns(at: string, value: unknown): void {
  if (!isRecord(value) || Object.keys(value).length === 0) {
    throw new TypeError(`${at}.columns must name at least one column`);
  }

  for (const [name, entry] of Object.entries(value)) {
    checkColumnName(`${at}.columns`, name);
    const type = isRecord(entry) ? entry["type"] : entry;

    if (!REPORT_COLUMN_TYPES.some((known) => known === type)) {
      throw new TypeError(
        `${at}.columns.${name} must be one of ${REPORT_COLUMN_TYPES.join(", ")}`,
      );
    }
  }
}

function checkWhere(at: string, value: unknown): void {
  if (value === undefined) {
    return;
  }

  if (!isRecord(value)) {
    throw new TypeError(`${at}.where must be an object of column to value`);
  }

  for (const [name, literal] of Object.entries(value)) {
    checkColumnName(`${at}.where`, name);

    if (!(
      literal === null ||
      typeof literal === "string" ||
      typeof literal === "boolean" ||
      (typeof literal === "number" && Number.isFinite(literal))
    )) {
      throw new TypeError(
        `${at}.where.${name} must be a string, number, boolean or null`,
      );
    }
  }
}

/** Checks one entity and returns it. */
export function checkReportEntity(
  value: unknown,
  where = "report entity",
): ReportEntity {
  assertReportEntity(value, where);

  return value;
}

function assertReportEntity(
  value: unknown,
  where: string,
): asserts value is ReportEntity {
  if (!isRecord(value)) {
    throw new TypeError(`${where} must be an object`);
  }

  const key = value["key"];

  if (typeof key !== "string" || !KEY.test(key)) {
    throw new TypeError(
      `${where}.key must be lowercase letters, digits and underscores`,
    );
  }

  const at = `${where} ${key}`;
  const table = value["table"];

  if (typeof table !== "string" || !TABLE.test(table)) {
    throw new TypeError(`${at}.table must be "table" or "schema.table"`);
  }

  checkColumns(at, value["columns"]);
  checkWhere(at, value["where"]);

  const permission = value["permission"];

  if (
    permission !== undefined &&
    (typeof permission !== "string" || !PERMISSION.test(permission))
  ) {
    throw new TypeError(`${at}.permission must be a permission key`);
  }

  if (value["tenant"] !== undefined) {
    checkColumnName(`${at}.tenant`, value["tenant"]);
  }

  if (value["tz"] !== undefined) {
    checkTimeZone(`${at}.tz`, value["tz"]);
  }

  if (
    value["includeDeleted"] !== undefined &&
    typeof value["includeDeleted"] !== "boolean"
  ) {
    throw new TypeError(`${at}.includeDeleted must be a boolean`);
  }

  if (value["label"] !== undefined && typeof value["label"] !== "string") {
    throw new TypeError(`${at}.label must be a string`);
  }
}

/**
 * Declares a table reports can run over. The key and the column names are kept
 * as literal types.
 *
 * ```ts
 * export const invoices = defineReportEntity({
 *   key: "invoices",
 *   table: "public.invoices",
 *   columns: { status: "text", issued_at: "date", total: "number" },
 * });
 * ```
 */
export function defineReportEntity<
  const K extends string,
  const C extends string,
>(entity: ReportEntity<K, C>): ReportEntity<K, C> {
  checkReportEntity(entity, "defineReportEntity");

  return entity;
}

/** `options.entities`: a list of entities, or an object of key to entity. */
export function reportEntitiesOf(
  value: unknown,
  where = "blocks.reports.options.entities",
): readonly ReportEntity[] {
  if (value === undefined) {
    return [];
  }

  if (!Array.isArray(value) && !isRecord(value)) {
    throw new TypeError(
      `${where} must be a list of defineReportEntity() definitions or an object of key to entity`,
    );
  }

  const entries: unknown[] = Array.isArray(value)
    ? value
    : Object.entries(value).map(([key, entry]) =>
        isRecord(entry) ? { key, ...entry } : entry,
      );

  const entities = entries.map((entry, index) =>
    checkReportEntity(entry, `${where}[${String(index)}]`),
  );

  const keys = new Set<string>();

  for (const entity of entities) {
    if (keys.has(entity.key)) {
      throw new TypeError(`${where}: entity "${entity.key}" is defined twice`);
    }

    keys.add(entity.key);
  }

  return entities;
}

/** The key a grouping comes back under: the field, or `field_bucket`. */
export const groupingKey = (grouping: ReportGrouping): string =>
  grouping.bucket === undefined
    ? grouping.field
    : `${grouping.field}_${grouping.bucket}`;

/** The key a measure comes back under. */
export const measureKey = (measure: ReportMeasure): string =>
  measure.key ??
  (measure.field === undefined
    ? measure.agg
    : `${measure.field}_${measure.agg}`);

type Issues = ReportIssue[];

function checkGroupings(
  list: unknown,
  at: string,
  entity: ReportEntity,
  issues: Issues,
): readonly ReportGrouping[] {
  if (list === undefined) {
    return [];
  }

  if (!Array.isArray(list)) {
    issues.push({ path: at, message: "must be a list of groupings" });

    return [];
  }

  const groupings: ReportGrouping[] = [];

  for (const [index, entry] of list.entries()) {
    const path = `${at}[${String(index)}]`;

    if (!isRecord(entry) || typeof entry["field"] !== "string") {
      issues.push({ path, message: "needs a field" });
      continue;
    }

    const column = Object.hasOwn(entity.columns, entry["field"])
      ? columnOf(entity.columns[entry["field"]] ?? "text")
      : undefined;

    if (column === undefined) {
      issues.push({
        path: `${path}.field`,
        message: `"${entry["field"]}" is not a column of ${entity.key}`,
      });
      continue;
    }

    const bucket = entry["bucket"];

    if (bucket !== undefined) {
      if (!REPORT_BUCKETS.some((known) => known === bucket)) {
        issues.push({
          path: `${path}.bucket`,
          message: `must be one of ${REPORT_BUCKETS.join(", ")}`,
        });
        continue;
      }

      if (!isDateType(column.type)) {
        issues.push({
          path: `${path}.bucket`,
          message: `only a date or timestamp column has buckets`,
        });
        continue;
      }
    }

    groupings.push({
      field: entry["field"],
      ...(typeof bucket === "string" &&
        REPORT_BUCKETS.some((known) => known === bucket) && {
          bucket: REPORT_BUCKETS.find((known) => known === bucket) ?? "day",
        }),
      ...(typeof entry["label"] === "string" && { label: entry["label"] }),
    });
  }

  return groupings;
}

function checkMeasures(
  list: unknown,
  entity: ReportEntity,
  issues: Issues,
): readonly ReportMeasure[] {
  if (!Array.isArray(list) || list.length === 0) {
    issues.push({ path: "measures", message: "needs at least one measure" });

    return [];
  }

  if (list.length > REPORT_MAX_MEASURES) {
    issues.push({
      path: "measures",
      message: `has at most ${String(REPORT_MAX_MEASURES)} measures`,
    });
  }

  const measures: ReportMeasure[] = [];

  for (const [index, entry] of list.entries()) {
    const path = `measures[${String(index)}]`;

    if (!isRecord(entry)) {
      issues.push({ path, message: "must be an object" });
      continue;
    }

    const agg = REPORT_AGGREGATES.find((known) => known === entry["agg"]);

    if (agg === undefined) {
      issues.push({
        path: `${path}.agg`,
        message: `must be one of ${REPORT_AGGREGATES.join(", ")}`,
      });
      continue;
    }

    const field = entry["field"];

    if (agg === "count" && field === undefined) {
      measures.push(measureOfEntry(entry, agg, undefined));
      continue;
    }

    if (typeof field !== "string" || !Object.hasOwn(entity.columns, field)) {
      issues.push({
        path: `${path}.field`,
        message:
          agg === "count"
            ? `"${String(field)}" is not a column of ${entity.key}`
            : `${agg} needs a column of ${entity.key}`,
      });
      continue;
    }

    const column = columnOf(entity.columns[field] ?? "text");

    if (
      agg !== "count" &&
      !REPORT_AGGREGATES_BY_TYPE[column.type].includes(agg)
    ) {
      issues.push({
        path: `${path}.agg`,
        message: `${agg} does not apply to a ${column.type} column`,
      });
      continue;
    }

    measures.push(measureOfEntry(entry, agg, field));
  }

  return measures;
}

function measureOfEntry(
  entry: Readonly<Record<string, unknown>>,
  agg: ReportAggregate,
  field: string | undefined,
): ReportMeasure {
  return {
    agg,
    ...(field !== undefined && { field }),
    ...(typeof entry["key"] === "string" && { key: entry["key"] }),
    ...(typeof entry["label"] === "string" && { label: entry["label"] }),
  };
}

interface FilterWalk {
  nodes: number;
}

function checkFilter(
  node: unknown,
  path: string,
  entity: ReportEntity,
  depth: number,
  walk: FilterWalk,
  issues: Issues,
): ReportFilterNode | undefined {
  walk.nodes += 1;

  if (walk.nodes > REPORT_MAX_FILTER_NODES) {
    if (walk.nodes === REPORT_MAX_FILTER_NODES + 1) {
      issues.push({
        path,
        message: `a filter has at most ${String(REPORT_MAX_FILTER_NODES)} nodes`,
      });
    }

    return undefined;
  }

  if (depth > REPORT_MAX_FILTER_DEPTH) {
    issues.push({
      path,
      message: `a filter nests at most ${String(REPORT_MAX_FILTER_DEPTH)} groups deep`,
    });

    return undefined;
  }

  if (!isRecord(node)) {
    issues.push({ path, message: "must be a group or a rule" });

    return undefined;
  }

  if (node["type"] === "group") {
    return checkGroup(node, path, entity, depth, walk, issues);
  }

  if (node["type"] === "rule") {
    return checkRule(node, path, entity, issues);
  }

  issues.push({ path: `${path}.type`, message: "must be group or rule" });

  return undefined;
}

function checkGroup(
  node: Readonly<Record<string, unknown>>,
  path: string,
  entity: ReportEntity,
  depth: number,
  walk: FilterWalk,
  issues: Issues,
): ReportFilterNode | undefined {
  const combinator = node["combinator"] ?? "and";
  const rules = node["rules"];

  if (combinator !== "and" && combinator !== "or") {
    issues.push({ path: `${path}.combinator`, message: "must be and or or" });

    return undefined;
  }

  if (!Array.isArray(rules)) {
    issues.push({ path: `${path}.rules`, message: "must be a list" });

    return undefined;
  }

  const kept: ReportFilterNode[] = [];

  for (const [index, rule] of rules.entries()) {
    const checked = checkFilter(
      rule,
      `${path}.rules[${String(index)}]`,
      entity,
      depth + 1,
      walk,
      issues,
    );

    if (checked !== undefined) {
      kept.push(checked);
    }
  }

  return { type: "group", combinator, rules: kept };
}

function valueIssue(
  type: ReportColumnType,
  arity: string,
  value: unknown,
): string | undefined {
  const one = (entry: unknown): boolean =>
    type === "number"
      ? typeof entry === "number" ||
        (typeof entry === "string" &&
          entry.trim() !== "" &&
          !Number.isNaN(Number(entry)))
      : type === "boolean"
        ? typeof entry === "boolean"
        : typeof entry === "string";

  switch (arity) {
    case "none": {
      return undefined;
    }

    case "one": {
      return one(value) ? undefined : `needs a ${type} value`;
    }

    case "many": {
      return Array.isArray(value) && value.length > 0 && value.every(one)
        ? undefined
        : `needs a list of ${type} values`;
    }

    default: {
      return Array.isArray(value) && value.length === 2 && value.every(one)
        ? undefined
        : `needs two ${type} values`;
    }
  }
}

function checkRule(
  node: Readonly<Record<string, unknown>>,
  path: string,
  entity: ReportEntity,
  issues: Issues,
): ReportFilterNode | undefined {
  const rawPath: unknown = node["path"];
  const field: unknown = Array.isArray(rawPath) ? rawPath[0] : undefined;

  if (
    !Array.isArray(node["path"]) ||
    node["path"].length !== 1 ||
    typeof field !== "string" ||
    !Object.hasOwn(entity.columns, field)
  ) {
    issues.push({
      path: `${path}.path`,
      message: `must name one column of ${entity.key}`,
    });

    return undefined;
  }

  const column = columnOf(entity.columns[field] ?? "text");
  const operator = typeof node["operator"] === "string" ? node["operator"] : "";

  if (operator !== "" && !REPORT_OPERATORS[column.type].includes(operator)) {
    issues.push({
      path: `${path}.operator`,
      message: `${operator || "an empty operator"} does not apply to a ${column.type} column`,
    });

    return undefined;
  }

  const arity = REPORT_OPERATOR_ARITY[operator] ?? "none";

  const problem =
    operator === "" ? undefined : valueIssue(column.type, arity, node["value"]);

  if (problem !== undefined) {
    issues.push({ path: `${path}.value`, message: problem });

    return undefined;
  }

  return {
    type: "rule",
    path: [field],
    operator,
    ...(node["value"] !== undefined && { value: node["value"] }),
    ...(node["negated"] === true && { negated: true }),
  };
}

function checkSort(
  list: unknown,
  keys: ReadonlySet<string>,
  issues: Issues,
): readonly ReportSort[] {
  if (list === undefined) {
    return [];
  }

  if (!Array.isArray(list)) {
    issues.push({ path: "sort", message: "must be a list" });

    return [];
  }

  const sorts: ReportSort[] = [];

  for (const [index, entry] of list.entries()) {
    const path = `sort[${String(index)}]`;

    if (
      !isRecord(entry) ||
      typeof entry["by"] !== "string" ||
      !keys.has(entry["by"])
    ) {
      issues.push({
        path: `${path}.by`,
        message: "must be the key of a grouping or a measure",
      });
      continue;
    }

    if (
      entry["dir"] !== undefined &&
      entry["dir"] !== "asc" &&
      entry["dir"] !== "desc"
    ) {
      issues.push({ path: `${path}.dir`, message: "must be asc or desc" });
      continue;
    }

    sorts.push({
      by: entry["by"],
      ...(entry["dir"] !== undefined && { dir: entry["dir"] }),
    });
  }

  return sorts;
}

function checkLimit(value: unknown, issues: Issues): number | undefined {
  if (value === undefined) {
    return undefined;
  }

  if (
    typeof value !== "number" ||
    !Number.isInteger(value) ||
    value < 1 ||
    value > REPORT_MAX_LIMIT
  ) {
    issues.push({
      path: "limit",
      message: `must be a whole number from 1 to ${String(REPORT_MAX_LIMIT)}`,
    });

    return undefined;
  }

  return value;
}

/**
 * Checks a definition against the entities and returns it normalized, or every
 * problem with its path. The SQL module refuses the same definitions, so a
 * definition that passes here compiles there.
 */
export function checkReportDefinition(
  value: unknown,
  entities: readonly ReportEntity[],
): ReportCheck {
  if (!isRecord(value)) {
    return { ok: false, issues: [{ path: "", message: "must be an object" }] };
  }

  const entity = entities.find((known) => known.key === value["entity"]);

  if (entity === undefined) {
    return {
      ok: false,
      issues: [
        {
          path: "entity",
          message:
            typeof value["entity"] === "string"
              ? `"${value["entity"]}" is not a report entity`
              : "needs the key of a report entity",
        },
      ],
    };
  }

  const issues: Issues = [];
  const rows = checkGroupings(value["rows"], "rows", entity, issues);
  const columns = checkGroupings(value["columns"], "columns", entity, issues);
  const measures = checkMeasures(value["measures"], entity, issues);

  if (rows.length + columns.length > REPORT_MAX_GROUPINGS) {
    issues.push({
      path: "rows",
      message: `rows and columns together have at most ${String(REPORT_MAX_GROUPINGS)} groupings`,
    });
  }

  const keys = [...rows, ...columns].map(groupingKey);
  const named = [...keys, ...measures.map(measureKey)];

  for (const key of named) {
    if (!KEY.test(key)) {
      issues.push({
        path: "measures",
        message: `the key "${key}" is not a plain name`,
      });
    }
  }

  if (new Set(named).size !== named.length) {
    issues.push({
      path: "measures",
      message: "two groupings or measures share a key",
    });
  }

  const filter =
    value["filter"] === undefined || value["filter"] === null
      ? undefined
      : checkFilter(value["filter"], "filter", entity, 1, { nodes: 0 }, issues);

  const sort = checkSort(value["sort"], new Set(named), issues);
  const limit = checkLimit(value["limit"], issues);

  if (issues.length > 0) {
    return { ok: false, issues };
  }

  return {
    ok: true,
    definition: {
      entity: entity.key,
      ...(filter !== undefined && { filter }),
      ...(rows.length > 0 && { rows }),
      ...(columns.length > 0 && { columns }),
      measures,
      ...(sort.length > 0 && { sort }),
      ...(limit !== undefined && { limit }),
    },
  };
}

/** The measure values of a group. */
export type ReportValues = Readonly<Record<string, number | string | null>>;

/** One cell of a run: the grouping values and the measure values of a group. */
export interface ReportCell {
  readonly rows: readonly unknown[];
  readonly columns: readonly unknown[];
  readonly values: ReportValues;
}

/** A pivot of a run's cells. */
export interface ReportPivot {
  /** One entry per distinct row key set, in first-seen order. */
  readonly rowKeys: readonly (readonly unknown[])[];
  /** One entry per distinct column key set, in first-seen order. */
  readonly columnKeys: readonly (readonly unknown[])[];
  /** `cells[r][c]` holds the measures of that row and column, or undefined. */
  readonly cells: readonly (readonly (ReportValues | undefined)[])[];
  /** The measures summed per row across the columns. */
  readonly rowTotals: readonly ReportValues[];
  /** The measures summed per column down the rows. */
  readonly columnTotals: readonly ReportValues[];
}

const same = (a: readonly unknown[], b: readonly unknown[]): boolean =>
  a.length === b.length && a.every((value, index) => value === b[index]);

function indexOfKey(
  list: (readonly unknown[])[],
  key: readonly unknown[],
): number {
  const found = list.findIndex((entry) => same(entry, key));

  if (found !== -1) {
    return found;
  }

  list.push(key);

  return list.length - 1;
}

/**
 * Turns the flat cells of a run into a matrix of rows by columns. Row and
 * column totals add the measures that sum (`count`, `sum` and `count_distinct`
 * across groups can overcount, so the totals of `avg`, `min`, `max` and
 * `count_distinct` measures are `null`; read the run's own `totals` for them).
 */
export function pivotCells(
  cells: readonly ReportCell[],
  measures: readonly ReportMeasure[],
): ReportPivot {
  const rowKeys: (readonly unknown[])[] = [];
  const columnKeys: (readonly unknown[])[] = [];
  const grid: Record<string, ReportValues>[] = [];

  for (const cell of cells) {
    const r = indexOfKey(rowKeys, cell.rows);
    const c = indexOfKey(columnKeys, cell.columns);
    const line = grid[r] ?? {};

    line[String(c)] = cell.values;
    grid[r] = line;
  }

  const additive = measures.filter(
    (measure) => measure.agg === "count" || measure.agg === "sum",
  );

  const empty = (): Record<string, number | string | null> =>
    Object.fromEntries(
      measures.map((measure) => [
        measureKey(measure),
        additive.includes(measure) ? 0 : null,
      ]),
    );

  const add = (
    total: Record<string, number | string | null>,
    values: ReportValues,
  ): void => {
    for (const measure of additive) {
      const key = measureKey(measure);
      const sum = total[key];
      const next = values[key];

      total[key] =
        (typeof sum === "number" ? sum : 0) +
        (typeof next === "number" ? next : 0);
    }
  };

  const rowTotals = rowKeys.map(() => empty());
  const columnTotals = columnKeys.map(() => empty());

  const matrix = rowKeys.map((_, r) =>
    columnKeys.map((__, c) => {
      const values = grid[r]?.[String(c)];

      if (values !== undefined) {
        add(rowTotals[r] ?? {}, values);
        add(columnTotals[c] ?? {}, values);
      }

      return values;
    }),
  );

  return { rowKeys, columnKeys, cells: matrix, rowTotals, columnTotals };
}
