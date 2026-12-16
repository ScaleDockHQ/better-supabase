import type { BlockSqlContext } from "../context.ts";
import type { DocumentContribution } from "../contributions.ts";

import { isRecord } from "../../core/guards.ts";
import { sqlIdent } from "../../core/template.ts";
import { uniqueContributions } from "../contributions.ts";
import { splitTable } from "../shared.ts";
import { onSettings } from "../subjects.ts";

const COLUMN = /^[a-z_][a-z0-9_]{0,62}$/;
const TYPE = /^[a-z][a-z0-9_-]{0,62}$/;
const FUNCTION = /^[a-z_][a-z0-9_]{0,62}\.[a-z_][a-z0-9_]{0,62}$/;

/** The lines of a document type that other documents are copied from. */
export interface LinkLines {
  /** `"schema"."table"`, quoted. */
  readonly table: string;
  readonly id: string;
  /** The column that holds the document's id. */
  readonly parent: string;
  /** The column that holds the line's quantity. */
  readonly quantity: string;
}

/** One document type that takes part in links. */
export interface LinkType {
  readonly type: string;
  /** `"schema"."table"`, quoted, when the type's header table is known. */
  readonly table: string | undefined;
  readonly id: string;
  readonly tenant: string;
  readonly lines: LinkLines | undefined;
  /** Past the source quantity a line may be linked, as a fraction (0.05). */
  readonly tolerance: number;
  /** The status change that cancels the document, when the table has one. */
  readonly cancel:
    | { readonly column: string; readonly values: readonly string[] }
    | undefined;
  /** `schema.function` that creates a draft of this type from another document. */
  readonly build: string | undefined;
  /** The permission key that reads the type, as a SQL literal. */
  readonly read: string | undefined;
}

const SETTING_KEYS = [
  "table",
  "id",
  "tenant",
  "lines",
  "tolerance",
  "cancel",
  "build",
] as const;

/** The block that contributes a common type, named when it is missing. */
const CONTRIBUTED_BY: Readonly<Record<string, string>> = {
  order: "orders",
  invoice: "invoices",
  quote: "quotes",
  purchase_order: "inventory",
  contract: "contracts",
  work_order: "dispatch",
};

function columnName(where: string, value: unknown): string {
  if (typeof value !== "string" || !COLUMN.test(value)) {
    throw new TypeError(`${where} must be a column name`);
  }

  return value;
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

function linesOf(where: string, value: unknown): LinkLines {
  if (!isRecord(value)) {
    throw new TypeError(`${where} must be { table, id?, parent, quantity }`);
  }

  return {
    table: qualify(`${where}.table`, value["table"]),
    id:
      value["id"] === undefined ? "id" : columnName(`${where}.id`, value["id"]),
    parent: columnName(`${where}.parent`, value["parent"]),
    quantity: columnName(`${where}.quantity`, value["quantity"]),
  };
}

function cancelOf(
  where: string,
  value: unknown,
): { readonly column: string; readonly values: readonly string[] } {
  if (
    !isRecord(value) ||
    !Array.isArray(value["values"]) ||
    value["values"].length === 0 ||
    value["values"].some((item) => typeof item !== "string")
  ) {
    throw new TypeError(
      `${where} must be { column, values } with the statuses that mean cancelled, or false`,
    );
  }

  return {
    column: columnName(`${where}.column`, value["column"]),
    values: value["values"].map(String),
  };
}

/** The document types the installed blocks contribute, by name. */
export const contributedDocuments = (
  ctx: BlockSqlContext,
): readonly DocumentContribution[] =>
  uniqueContributions(
    ctx.instance,
    ctx.contributions("document-links"),
    (document) => document.type,
  );

const contributedType = (document: DocumentContribution): LinkType => ({
  type: document.type,
  table: document.table,
  id: document.id,
  tenant: document.tenant,
  lines: document.lines,
  tolerance: 0,
  cancel: document.cancel,
  build: undefined,
  read: document.read,
});

/**
 * The document types that take part in links: those the installed blocks
 * contribute, and those of `blocks.<instance>.on`, checked. An entry for a
 * contributed type changes only the settings it names; any other type needs its
 * own `table`.
 */
export function linkTypes(ctx: BlockSqlContext): readonly LinkType[] {
  const contributed = new Map(
    contributedDocuments(ctx).map((document) => [
      document.type,
      contributedType(document),
    ]),
  );

  const configured = Object.entries(onSettings(ctx)).map(([type, raw]) =>
    configuredType(ctx, type, raw, contributed.get(type)),
  );

  const named = new Set(configured.map((each) => each.type));

  return [
    ...configured,
    ...[...contributed.values()].filter((each) => !named.has(each.type)),
  ];
}

function configuredType(
  ctx: BlockSqlContext,
  type: string,
  raw: unknown,
  contributed: LinkType | undefined,
): LinkType {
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

  const block = Object.hasOwn(CONTRIBUTED_BY, type)
    ? CONTRIBUTED_BY[type]
    : undefined;

  if (
    raw["table"] === undefined &&
    contributed === undefined &&
    block !== undefined
  ) {
    throw new TypeError(
      `${where}: give a table, or install the ${block} block that has the ${type} documents`,
    );
  }

  // A table of the app's own replaces what the block contributed as a whole.
  const base = raw["table"] === undefined ? contributed : undefined;
  const tolerance = raw["tolerance"] ?? 0;

  if (
    typeof tolerance !== "number" ||
    !Number.isFinite(tolerance) ||
    tolerance < 0 ||
    tolerance > 1
  ) {
    throw new TypeError(
      `${where}.tolerance must be a fraction from 0 to 1, such as 0.05 for 5%`,
    );
  }

  const build = raw["build"];

  if (
    build !== undefined &&
    (typeof build !== "string" || !FUNCTION.test(build))
  ) {
    throw new TypeError(
      `${where}.build must be "schema.function", the function that creates a draft from another document`,
    );
  }

  const lines =
    raw["lines"] === undefined
      ? base?.lines
      : linesOf(`${where}.lines`, raw["lines"]);

  const table =
    raw["table"] === undefined
      ? base?.table
      : qualify(`${where}.table`, raw["table"]);

  if (lines !== undefined && table === undefined) {
    throw new TypeError(
      `${where}.table is needed with lines: the document's own table`,
    );
  }

  const cancel =
    raw["cancel"] === false
      ? undefined
      : raw["cancel"] === undefined
        ? base?.cancel
        : cancelOf(`${where}.cancel`, raw["cancel"]);

  if (cancel !== undefined && table === undefined) {
    throw new TypeError(
      `${where}.table is needed with cancel: the document's own table`,
    );
  }

  return {
    type,
    table,
    id:
      raw["id"] === undefined
        ? (base?.id ?? "id")
        : columnName(`${where}.id`, raw["id"]),
    tenant:
      raw["tenant"] === undefined
        ? (base?.tenant ??
          ctx.tenantColumn ??
          ctx.naming.rename("organization_id"))
        : columnName(`${where}.tenant`, raw["tenant"]),
    lines,
    tolerance,
    cancel,
    build,
    read: base?.read,
  };
}
