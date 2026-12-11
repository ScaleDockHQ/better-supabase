import type { BlockSqlContext } from "../context.ts";

import { isRecord } from "../../core/guards.ts";
import { sqlIdent } from "../../core/template.ts";
import { declared } from "../line-items-sql.ts";
import { splitTable } from "../shared.ts";
import { onSettings } from "../subjects.ts";

const COLUMN = /^[a-z_][a-z0-9_]{0,62}$/;
const TYPE = /^[a-z][a-z0-9_-]{0,62}$/;

/** A child table whose rows follow the state of their parent document. */
export interface LifecycleChild {
  /** `"schema"."table"`, quoted. */
  readonly table: string;
  /** The column that holds the parent's id. */
  readonly key: string;
}

/** One record type that follows the submit, cancel and amend lifecycle. */
export interface LifecycleType {
  readonly type: string;
  /** `"schema"."table"`, quoted. */
  readonly table: string;
  readonly id: string;
  readonly tenant: string;
  /** The column that holds the document's number, when it has one. */
  readonly name: string | undefined;
  /**
   * `allow`: only these columns change after submit. `freeze`: only these
   * columns are locked after submit.
   */
  readonly mode: "allow" | "freeze";
  readonly columns: readonly string[];
  /** Column to the text value an amended copy starts with; null drops it. */
  readonly reset: Readonly<Record<string, string | null>>;
  /** Columns an amended copy does not take from the original. */
  readonly skip: readonly string[];
  readonly children: readonly LifecycleChild[];
}

const SETTING_KEYS = [
  "table",
  "id",
  "tenant",
  "name",
  "allow",
  "freeze",
  "reset",
  "skip",
  "children",
] as const;

interface Builtin {
  readonly block: string;
  readonly table: string;
  readonly name: readonly string[];
  readonly freeze: readonly string[];
  readonly children?: { readonly table: string; readonly key: string };
}

/**
 * The installed blocks a type name picks up without a `table`. They freeze what
 * identifies the document and what it is worth, and leave the status and
 * payment columns their own functions keep writing.
 */
const BUILTINS: Readonly<Record<string, Builtin>> = {
  invoice: {
    block: "invoices",
    table: "invoices",
    name: ["identifier", "number"],
    freeze: [
      "kind",
      "number",
      "identifier",
      "original",
      "companyType",
      "companyId",
      "contactType",
      "contactId",
      "currency",
      "issuedOn",
      "suppliedOn",
      "direction",
      "pricesIncludeTax",
      "depositBps",
      "depositAmount",
      "discountBps",
      "discountAmount",
      "listTotal",
      "discountTotal",
      "subtotal",
      "taxTotal",
      "total",
    ],
    children: { table: "lines", key: "parent" },
  },
  quote: {
    block: "quotes",
    table: "quotes",
    name: ["identifier", "number"],
    freeze: [
      "number",
      "identifier",
      "revision",
      "companyType",
      "companyId",
      "contactType",
      "contactId",
    ],
  },
  timesheet: {
    block: "time-entries",
    table: "timesheets",
    name: [],
    freeze: ["user", "week"],
  },
  payroll_run: {
    block: "payroll-export",
    table: "runs",
    name: ["label"],
    freeze: ["periodFrom", "periodTo", "format"],
  },
};

/** The record types a built-in preset can fill in without a `table`. */
export const BUILTIN_TYPES: readonly string[] = Object.keys(BUILTINS);

function columnName(where: string, value: unknown): string {
  if (typeof value !== "string" || !COLUMN.test(value)) {
    throw new TypeError(`${where} must be a column name`);
  }

  return value;
}

function columnList(where: string, value: unknown): readonly string[] {
  if (!Array.isArray(value)) {
    throw new TypeError(`${where} must be a list of column names`);
  }

  return value.map((item, index) =>
    columnName(`${where}[${String(index)}]`, item),
  );
}

function qualify(where: string, value: unknown): string {
  if (typeof value !== "string") {
    throw new TypeError(`${where} must be "table" or "schema.table"`);
  }

  try {
    const [schema, table] = splitTable(value);
    columnName(where, schema);
    columnName(where, table);

    return `${sqlIdent(schema)}.${sqlIdent(table)}`;
  } catch {
    throw new TypeError(`${where} must be "table" or "schema.table"`);
  }
}

function childList(where: string, value: unknown): readonly LifecycleChild[] {
  if (!Array.isArray(value)) {
    throw new TypeError(`${where} must be a list of { table, key }`);
  }

  return value.map((item, index) => {
    const at = `${where}[${String(index)}]`;

    if (!isRecord(item)) {
      throw new TypeError(`${at} must be { table, key }`);
    }

    return {
      table: qualify(`${at}.table`, item["table"]),
      key: columnName(`${at}.key`, item["key"]),
    };
  });
}

function resetMap(
  where: string,
  value: unknown,
): Readonly<Record<string, string | null>> {
  if (!isRecord(value)) {
    throw new TypeError(`${where} must be an object of column to text or null`);
  }

  return Object.fromEntries(
    Object.entries(value).map(([column, to]) => {
      columnName(`${where}.${column}`, column);

      if (to !== null && typeof to !== "string") {
        throw new TypeError(`${where}.${column} must be text or null`);
      }

      return [column, to];
    }),
  );
}

/** The physical column of a built-in's logical column, when the block has it. */
function physical(
  block: BlockSqlContext,
  table: string,
  logical: string,
): string | undefined {
  return declared(block, table, logical)
    ? block.colName(table, logical)
    : undefined;
}

function builtinType(
  ctx: BlockSqlContext,
  type: string,
  preset: Builtin,
): Partial<LifecycleType> {
  if (!ctx.installed(preset.block)) {
    throw new TypeError(
      `blocks.${ctx.instance}.on.${type}: give a table, or install the ${preset.block} block that the ${type} preset reads`,
    );
  }

  const block = ctx.of(preset.block);

  const freeze = preset.freeze
    .map((logical) => physical(block, preset.table, logical))
    .filter((column): column is string => column !== undefined);

  const name = preset.name
    .map((logical) => physical(block, preset.table, logical))
    .find((column) => column !== undefined);

  const child = preset.children;

  const childKey =
    child === undefined ? undefined : physical(block, child.table, child.key);

  return {
    table: block.table(preset.table),
    id: block.colName(preset.table, "id"),
    tenant: block.colName(preset.table, "tenant"),
    ...(name === undefined ? {} : { name }),
    mode: "freeze",
    columns: freeze,
    children:
      child === undefined || childKey === undefined
        ? []
        : [{ table: block.table(child.table), key: childKey }],
  };
}

/**
 * The record types `blocks.<instance>.on` puts under the lifecycle, checked. A
 * type with no `table` reads the installed block its name stands for
 * (`invoice`, `quote`, `timesheet`, `payroll_run`) or the app's
 * `config.recordTypes` entry of that name.
 */
export function lifecycleTypes(ctx: BlockSqlContext): readonly LifecycleType[] {
  return Object.entries(onSettings(ctx)).map(([type, raw]) => {
    const where = `blocks.${ctx.instance}.on.${type}`;

    if (!TYPE.test(type)) {
      throw new TypeError(
        `blocks.${ctx.instance}.on: "${type}" must be lowercase letters, digits, hyphens and underscores`,
      );
    }

    if (!isRecord(raw)) {
      throw new TypeError(`${where} must be an object`);
    }

    for (const key of Object.keys(raw)) {
      // SAFETY: widening the tuple to strings only lets `includes` take any key.
      if (!(SETTING_KEYS as readonly string[]).includes(key)) {
        throw new TypeError(
          `${where}.${key} is not an option. Options: ${SETTING_KEYS.join(", ")}`,
        );
      }
    }

    const preset = Object.hasOwn(BUILTINS, type) ? BUILTINS[type] : undefined;
    const registered = ctx.subjects[type];

    const base: Partial<LifecycleType> =
      raw["table"] === undefined && registered !== undefined
        ? {
            table: qualify(`${where}.table`, registered.table),
            id: registered.id ?? "id",
            ...(typeof registered.tenant === "string"
              ? { tenant: registered.tenant }
              : {}),
          }
        : raw["table"] === undefined && preset !== undefined
          ? builtinType(ctx, type, preset)
          : {};

    const table =
      raw["table"] === undefined
        ? base.table
        : qualify(`${where}.table`, raw["table"]);

    if (table === undefined) {
      throw new TypeError(
        `${where}.table is needed: name the table, register "${type}" in config.recordTypes${preset === undefined ? "" : `, or install the ${preset.block} block`}`,
      );
    }

    const allow =
      raw["allow"] === undefined
        ? undefined
        : columnList(`${where}.allow`, raw["allow"]);

    const freeze =
      raw["freeze"] === undefined
        ? undefined
        : columnList(`${where}.freeze`, raw["freeze"]);

    if (allow !== undefined && freeze !== undefined) {
      throw new TypeError(
        `${where}: set allow (only these columns change) or freeze (only these are locked), not both`,
      );
    }

    const mode =
      allow === undefined
        ? freeze === undefined
          ? (base.mode ?? "allow")
          : "freeze"
        : "allow";

    const columns = allow ?? freeze ?? base.columns ?? [];

    const nameColumn =
      raw["name"] === undefined
        ? base.name
        : columnName(`${where}.name`, raw["name"]);

    return {
      type,
      table,
      id:
        raw["id"] === undefined
          ? (base.id ?? "id")
          : columnName(`${where}.id`, raw["id"]),
      tenant:
        raw["tenant"] === undefined
          ? (base.tenant ??
            ctx.tenantColumn ??
            ctx.naming.rename("organization_id"))
          : columnName(`${where}.tenant`, raw["tenant"]),
      name: nameColumn,
      mode,
      columns,
      reset:
        raw["reset"] === undefined
          ? {}
          : resetMap(`${where}.reset`, raw["reset"]),
      skip:
        raw["skip"] === undefined
          ? []
          : columnList(`${where}.skip`, raw["skip"]),
      children:
        raw["children"] === undefined
          ? (base.children ?? [])
          : childList(`${where}.children`, raw["children"]),
    };
  });
}
