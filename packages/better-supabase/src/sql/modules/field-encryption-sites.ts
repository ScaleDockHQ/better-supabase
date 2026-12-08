import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlLayout } from "../module-types.ts";

import { encryptedColumns } from "../../config/app-access.ts";
import { sqlIdent } from "../../core/template.ts";
import { appTableScope } from "./app-table-scope.ts";

/** Whose key encrypts a row: a tenant's, a user's or the app's. */
export type FieldKeyOwnerKind = "tenant" | "user" | "app";

/** An app table whose columns hold ciphertext under the field keys. */
export interface AppCipherTable {
  /** The table name in `public`. */
  readonly name: string;
  /** `public.<name>`, quoted. */
  readonly table: string;
  /** The encrypted column names. */
  readonly columns: readonly string[];
  readonly kind: FieldKeyOwnerKind;
  /** The key owner of row `x`, as text. */
  readonly owner: string;
}

/** The key owner of row `x` as text; `column` holds its tenant or user. */
function ownerOf(kind: FieldKeyOwnerKind, column: string): string {
  switch (kind) {
    case "tenant": {
      return `'tenant:' || (x.${sqlIdent(column)})::text`;
    }

    case "user": {
      return `'user:' || (x.${sqlIdent(column)})::text`;
    }

    case "app": {
      return "'app'";
    }

    default: {
      const never: never = kind;

      return never;
    }
  }
}

/** The default scope column of a kind of owner. */
const scopeColumn = (ctx: BlockSqlContext, kind: FieldKeyOwnerKind): string =>
  kind === "tenant" ? ctx.naming.rename("organization_id") : "user_id";

const IDENT = /^[a-z_][a-z0-9_$]{0,62}$/u;
const KINDS: readonly FieldKeyOwnerKind[] = ["tenant", "user", "app"];
const WHERE = "blocks.field-encryption.options.sealed";

const identOf = (value: unknown, where: string): string => {
  if (typeof value !== "string" || !IDENT.test(value)) {
    throw new TypeError(`${where} must be a lowercase SQL name`);
  }

  return value;
};

/** The key column types a `sealed` entry's reveal function takes. */
const REVEAL_TYPES: readonly string[] = ["uuid", "text", "bigint", "integer"];

/** A schema-qualified function name in lowercase. */
const FUNCTION_NAME = /^[a-z_][a-z0-9_]*\.[a-z_][a-z0-9_]*$/u;

/** `reveal` of a `sealed` entry: the decrypting function the module writes. */
export interface SealedReveal {
  /** The column the function looks rows up by. */
  readonly by: string;
  /** That column's type. */
  readonly type: string;
  /**
   * `schema.function(owner, key) returns boolean`; absent for the service role
   * only.
   */
  readonly guard?: string;
}

/** A `sealed` entry: its cipher table, and whether the module seals it. */
export interface SealedSite extends AppCipherTable {
  /** `trigger: true`: the module writes the seal trigger. */
  readonly trigger: boolean;
  /** `reveal`: the module writes the reveal function. */
  readonly reveal?: SealedReveal;
  /** The table's schema and name. */
  readonly schema: string;
  readonly relation: string;
  /** The column that holds the row's tenant or user; unused for `app`. */
  readonly scopeColumn: string;
}

/**
 * The `reveal` of a `sealed` entry, checked: `true` or `{ by?, type?, guard?
 * }`.
 */
function revealOf(value: unknown, where: string): SealedReveal | undefined {
  if (value === undefined || value === false) {
    return undefined;
  }

  if (value === true) {
    return { by: "id", type: "uuid" };
  }

  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new TypeError(
      `${where} must be true or { by?, type?, guard? }, such as { by: "connection_id", guard: "public.connection_secret_reveal_allowed" }`,
    );
  }

  const fields = new Map<string, unknown>(Object.entries(value));
  const by = fields.get("by") ?? "id";
  const type = fields.get("type") ?? "uuid";
  const guard = fields.get("guard");

  if (typeof type !== "string" || !REVEAL_TYPES.includes(type)) {
    throw new TypeError(`${where}.type must be ${REVEAL_TYPES.join(", ")}`);
  }

  if (
    guard !== undefined &&
    (typeof guard !== "string" || !FUNCTION_NAME.test(guard))
  ) {
    throw new TypeError(
      `${where}.guard must be a "schema.function" name in lowercase`,
    );
  }

  return {
    by: identOf(by, `${where}.by`),
    type,
    ...(guard === undefined ? {} : { guard }),
  };
}

/** One `sealed` entry, checked. */
function sealedEntry(
  ctx: BlockSqlContext,
  entry: unknown,
  index: number,
): SealedSite {
  const where = `${WHERE}[${String(index)}]`;

  if (typeof entry !== "object" || entry === null || Array.isArray(entry)) {
    throw new TypeError(
      `${where} must be { table, columns, owner, column? }, such as { table: "public.client_notes", columns: ["diagnosis"], owner: "tenant" }`,
    );
  }

  const fields = new Map<string, unknown>(Object.entries(entry));
  const table = fields.get("table");

  const [schema, name, extra]: readonly (string | undefined)[] =
    typeof table === "string" ? table.split(".") : [];

  if (name === undefined || extra !== undefined) {
    throw new TypeError(`${where}.table must be schema.table`);
  }

  const columns = fields.get("columns");

  if (!Array.isArray(columns) || columns.length === 0) {
    throw new TypeError(`${where}.columns must list at least one column`);
  }

  const owner = KINDS.find((kind) => kind === fields.get("owner"));

  if (owner === undefined) {
    throw new TypeError(`${where}.owner must be tenant, user or app`);
  }

  const scope = fields.get("column");

  const column =
    scope === undefined
      ? scopeColumn(ctx, owner)
      : identOf(scope, `${where}.column`);

  const trigger = fields.get("trigger") ?? false;

  if (typeof trigger !== "boolean") {
    throw new TypeError(`${where}.trigger must be true or false`);
  }

  const reveal = revealOf(fields.get("reveal"), `${where}.reveal`);

  return {
    trigger,
    ...(reveal === undefined ? {} : { reveal }),
    schema: identOf(schema, `${where}.table`),
    relation: identOf(name, `${where}.table`),
    scopeColumn: column,
    name: schema === "public" ? name : `${schema}.${name}`,
    table: `${sqlIdent(identOf(schema, `${where}.table`))}.${sqlIdent(identOf(name, `${where}.table`))}`,
    columns: columns.map((each, at) =>
      identOf(each, `${where}.columns[${String(at)}]`),
    ),
    kind: owner,
    owner: ownerOf(owner, column),
  };
}

/** The columns `options.sealed` lists, which the app's own SQL seals. */
export function sealedColumns(ctx: BlockSqlContext): readonly SealedSite[] {
  const sealed = ctx.option("sealed");

  if (sealed === undefined) {
    return [];
  }

  if (!Array.isArray(sealed)) {
    throw new TypeError(`${WHERE} must be a list of { table, columns, owner }`);
  }

  return sealed.map((entry: unknown, index) => sealedEntry(ctx, entry, index));
}

/** The app tables that encrypt columns, with the owner of each row. */
export function encryptedAppTables(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): readonly AppCipherTable[] {
  return Object.entries(layout.appTables ?? {}).flatMap(
    ([name, config]): AppCipherTable[] => {
      const columns = encryptedColumns(config);

      if (columns.length === 0) {
        return [];
      }

      const scope = appTableScope(config, layout);
      const kind: FieldKeyOwnerKind = scope === "none" ? "app" : scope;

      return [
        {
          name,
          table: `${sqlIdent("public")}.${sqlIdent(name)}`,
          columns,
          kind,
          owner: ownerOf(kind, scopeColumn(ctx, kind)),
        },
      ];
    },
  );
}
