import type {
  OfflinePack,
  PackCondition,
  PackTable,
  PackValue,
  PackWhere,
} from "../../powersync/index.ts";

import { byCodePoint } from "../compare.ts";

/** A block table a pack names, as the app installs it. */
export interface PackResolvedTable {
  /** `schema.table`. */
  readonly qualified: string;
  /** The database column of each logical column the table has. */
  readonly columns: ReadonlyMap<string, string>;
  /** The Postgres type of each database column. */
  readonly types: ReadonlyMap<string, string>;
}

/**
 * What `compilePack` reads about the app: `powersync streams` builds it from
 * the rendered block files and the config.
 */
export interface PackSource {
  /** The table, or a message saying why it can't be found. */
  table(
    instance: string,
    block: string,
    table: string,
  ): PackResolvedTable | string;
  /** The `using` expressions of the select policies on `qualified`. */
  policies(qualified: string): TablePolicies;
  /**
   * The query of the organization ids where the signed-in user holds `key`, or
   * `undefined` when roles don't decide it (another access model).
   */
  readers(instance: string, block: string, key: string): string | undefined;
  /**
   * The query of the record ids `check` (a function such as `inspection_role`)
   * returns a value for, or `undefined` when no table of the block declares it
   * as its `membership` check.
   */
  members?(instance: string, block: string, check: string): string | undefined;
}

/** One table a compiled pack streams. */
export interface CompiledPackTable {
  /** The table's key in the pack. */
  readonly key: string;
  readonly qualified: string;
  /** The SQLite table name, which is the database table's. */
  readonly name: string;
  readonly query: string;
  /** Database column to Postgres type. */
  readonly columns: ReadonlyMap<string, string>;
  /** Logical column to database column. */
  readonly logical: ReadonlyMap<string, string>;
}

/** A pack as one PowerSync sync stream. */
export interface CompiledPack {
  readonly name: string;
  readonly parameters: readonly string[];
  /** The stream's CTEs: one per permission key or membership a policy reads by. */
  readonly with: Readonly<Record<string, string>>;
  readonly tables: readonly CompiledPackTable[];
}

const SAFE_IDENT = /^[a-z_][a-z0-9_]*$/;

const ident = (name: string): string =>
  SAFE_IDENT.test(name) ? name : `"${name.replaceAll('"', '""')}"`;

const qualifiedIdent = (qualified: string): string => {
  const dot = qualified.indexOf(".");

  return `${ident(qualified.slice(0, dot))}.${ident(qualified.slice(dot + 1))}`;
};

const sqlText = (text: string): string => `'${text.replaceAll("'", "''")}'`;

const unquote = (name: string): string =>
  name.startsWith('"') ? name.slice(1, -1).replaceAll('""', '"') : name;

/** The text inside the parenthesis that opens at `open`, or undefined. */
function balanced(text: string, open: number): string | undefined {
  let depth = 0;
  let quoted = false;

  for (let index = open; index < text.length; index += 1) {
    const char = text[index];

    if (char === "'") {
      quoted = !quoted;
    } else if (!quoted && char === "(") {
      depth += 1;
    } else if (!quoted && char === ")") {
      depth -= 1;

      if (depth === 0) {
        return text.slice(open + 1, index);
      }
    }
  }

  return undefined;
}

/** The `using` expressions of a table's select policies, by kind. */
export interface TablePolicies {
  readonly permissive: readonly string[];
  readonly restrictive: readonly string[];
}

const POLICY =
  /create policy\s+(?:"(?:[^"]|"")+"|[\w$]+)\s+on\s+((?:"(?:[^"]|"")+"|[\w$]+)\.(?:"(?:[^"]|"")+"|[\w$]+))\s+(?:as\s+(permissive|restrictive)\s+)?for\s+(select|all)\b[^;]*?\busing\s*\(/gi;

/** The select policies of every table in `texts`, by `schema.table`. */
export function selectPolicies(
  texts: readonly string[],
): ReadonlyMap<string, TablePolicies> {
  const found = new Map<
    string,
    { permissive: string[]; restrictive: string[] }
  >();

  for (const text of texts) {
    for (const match of text.matchAll(POLICY)) {
      const table = match[1]!
        .split(".")
        .map((part) => unquote(part.trim()))
        .join(".");

      const entry = found.get(table) ?? { permissive: [], restrictive: [] };
      found.set(table, entry);

      const using = balanced(text, match.index + match[0].length - 1);
      // An unreadable restrictive policy still narrows: keep it as "false".
      const expression = using?.replaceAll(/\s+/g, " ").trim() ?? "false";

      if (match[2]?.toLowerCase() === "restrictive") {
        entry.restrictive.push(expression);
      } else if (using !== undefined) {
        entry.permissive.push(expression);
      }
    }
  }

  return found;
}

/** `expression` split on its top-level `or`s. */
function disjuncts(expression: string): string[] {
  const parts: string[] = [];
  let depth = 0;
  let quoted = false;
  let start = 0;

  for (let index = 0; index < expression.length; index += 1) {
    const char = expression[index];

    if (char === "'") {
      quoted = !quoted;
    } else if (!quoted && char === "(") {
      depth += 1;
    } else if (!quoted && char === ")") {
      depth -= 1;
    } else if (
      !quoted &&
      depth === 0 &&
      /^\sor\s/i.test(expression.slice(index, index + 4))
    ) {
      parts.push(expression.slice(start, index).trim());
      start = index + 4;
      index += 3;
    }
  }

  parts.push(expression.slice(start).trim());

  return parts;
}

const COLUMN = String.raw`("(?:[^"]|"")+"|[a-z_][a-z0-9_]*)`;

const READER_TERM = new RegExp(
  String.raw`^${COLUMN} = any\(array\(select [\w."]+\.tenant_ids_with\('((?:[^']|'')+)'\)\)\)$`,
  "i",
);

const UID = String.raw`\(select auth\.uid\(\)\)`;

const USER_TERM = new RegExp(
  String.raw`^(?:${COLUMN} = ${UID}|${UID} = ${COLUMN})$`,
  "i",
);

const MEMBERSHIP_TERM = new RegExp(
  String.raw`^(?:[a-z_][a-z0-9_]*|"(?:[^"]|"")+")\.("(?:[^"]|"")+"|[a-z_][a-z0-9_]*)\(${COLUMN}\) is not null$`,
  "i",
);

/**
 * A policy term a stream can state: a tenant read check, the user's own row, or
 * a row of a record the user is a member of.
 */
export type AccessTerm =
  | { readonly kind: "readers"; readonly column: string; readonly key: string }
  | {
      readonly kind: "members";
      readonly column: string;
      readonly check: string;
    }
  | { readonly kind: "user"; readonly column: string };

function strip(term: string): string {
  let current = term.trim();

  while (
    current.startsWith("(") &&
    balanced(current, 0)?.length === current.length - 2
  ) {
    current = current.slice(1, -1).trim();
  }

  return current;
}

/**
 * The branches of an `or` tree: `a or (b or c)` is `a`, `b` and `c`. A row that
 * meets any branch meets the expression.
 */
export function branches(expression: string): string[] {
  const parts = disjuncts(strip(expression)).map(strip);

  return parts.length === 1 ? parts : parts.flatMap(branches);
}

/** The term a stream can state for one branch, if any. */
function accessTerm(branch: string): AccessTerm | undefined {
  const reader = READER_TERM.exec(branch);

  if (reader !== null) {
    return {
      kind: "readers",
      column: unquote(reader[1]!),
      key: reader[2]!.replaceAll("''", "'"),
    };
  }

  const member = MEMBERSHIP_TERM.exec(branch);

  if (member !== null) {
    return {
      kind: "members",
      column: unquote(member[2]!),
      check: unquote(member[1]!),
    };
  }

  const user = USER_TERM.exec(branch);

  return user === null
    ? undefined
    : { kind: "user", column: unquote(user[1] ?? user[2]!) };
}

const MEMBER_TERM = new RegExp(
  String.raw`^${COLUMN} = any\(array\(select [\w."]+\.member_organization_ids\(\)\)\)$`,
  "i",
);

/**
 * Whether every restrictive policy admits the rows of `branch`: one of its
 * branches is the same, or, for a tenant read check, one keeps the tenant to
 * the user's organizations, which the read check implies.
 */
function admitted(
  branch: string,
  term: AccessTerm,
  restrictive: readonly (readonly string[])[],
): boolean {
  return restrictive.every((policy) =>
    policy.some((each) => {
      if (each === branch) {
        return true;
      }

      const member = MEMBER_TERM.exec(each);

      return (
        member !== null &&
        term.kind === "readers" &&
        unquote(member[1]!) === term.column
      );
    }),
  );
}

/**
 * The terms of a table's select policies a sync stream can state. Each is one
 * branch of a permissive policy that every restrictive policy admits, so a row
 * that meets any of them is one the user can read; the branches a stream can't
 * state are left out, which only narrows the rows.
 */
export function accessTerms(policies: TablePolicies): AccessTerm[] {
  const restrictive = policies.restrictive.map(branches);

  return policies.permissive.flatMap(branches).flatMap((branch) => {
    const term = accessTerm(branch);

    return term !== undefined && admitted(branch, term, restrictive)
      ? [term]
      : [];
  });
}

const cteName = (prefix: "readers" | "by", name: string): string =>
  `${prefix}_${name.replaceAll(/[^a-z0-9]+/gi, "_").toLowerCase()}`;

interface Resolved {
  readonly key: string;
  readonly spec: PackTable;
  readonly instance: string;
  readonly block: string;
  readonly table: PackResolvedTable;
}

/**
 * Compiles a pack to one PowerSync sync stream (ADR 1332). Each table's rows
 * are the ones its select policy lets the user read, stated by the policy's own
 * terms: a tenant read check becomes membership in the organizations whose
 * roles grant the key, a user column becomes `auth.user_id()`, and a membership
 * check becomes the records the user has a membership row for. The pack's
 * conditions and joins narrow those rows further. A table whose policy has no
 * term a stream can state, or a restrictive policy, fails the compile:
 * PowerSync replicates past row-level security.
 */
export function compilePack(
  pack: OfflinePack,
  source: PackSource,
): CompiledPack {
  const failure = (message: string): Error =>
    new Error(`gen.powersync: pack ${pack.name}: ${message}`);

  const parameters = pack.parameters ?? [];
  const ctes: Record<string, string> = {};
  const resolved = new Map<string, Resolved>();

  for (const [key, spec] of Object.entries(pack.tables)) {
    const dot = spec.table.indexOf(".");
    const block = spec.table.slice(0, dot);
    const instance = spec.instance ?? block;
    const table = source.table(instance, block, spec.table.slice(dot + 1));

    if (typeof table === "string") {
      throw failure(`${key}: ${table}`);
    }

    resolved.set(key, { key, spec, instance, block, table });
  }

  const columnOf = (entry: Resolved, logical: string): string => {
    const name = entry.table.columns.get(logical);

    if (name === undefined) {
      throw failure(
        `${entry.key}: ${entry.spec.table} has no column ${logical} in the rendered SQL`,
      );
    }

    return name;
  };

  const value = (entry: Resolved, given: PackValue): string => {
    if (typeof given === "object") {
      if (!parameters.includes(given.parameter)) {
        throw failure(
          `${entry.key} reads the parameter ${given.parameter}, which the pack doesn't declare`,
        );
      }

      return `subscription.parameter(${sqlText(given.parameter)})`;
    }

    if (typeof given === "boolean") {
      return given ? "1" : "0";
    }

    return typeof given === "number" ? String(given) : sqlText(given);
  };

  const condition = (
    entry: Resolved,
    column: string,
    given: PackCondition,
  ): string[] => {
    const name = ident(columnOf(entry, column));

    if (given === "user") {
      return [`${name} = auth.user_id()`];
    }

    if ("equals" in given) {
      return [`${name} = ${value(entry, given.equals)}`];
    }

    if ("in" in given) {
      // Sync streams document `IN` over a subquery or an array, not a literal
      // list, so a list is a chain of equalities.
      const each = given.in.map((one) => `${name} = ${value(entry, one)}`);

      if (each.length === 0) {
        return ["FALSE"];
      }

      return [each.length === 1 ? each[0]! : `(${each.join(" OR ")})`];
    }

    if ("isNull" in given) {
      return [`${name} IS NULL`];
    }

    if ("notNull" in given) {
      return [`${name} IS NOT NULL`];
    }

    const bounds = [
      ["gt", ">"],
      ["gte", ">="],
      ["lt", "<"],
      ["lte", "<="],
    ] as const;

    return bounds.flatMap(([bound, operator]) => {
      const limit = given[bound];

      return limit === undefined
        ? []
        : [`${name} ${operator} ${value(entry, limit)}`];
    });
  };

  const conditions = (entry: Resolved, where: PackWhere | undefined) =>
    Object.entries(where ?? {}).flatMap(([column, given]) =>
      given === undefined ? [] : condition(entry, column, given),
    );

  const access = (entry: Resolved): string => {
    const terms = new Set(
      accessTerms(source.policies(entry.table.qualified)).flatMap(
        (term): string[] => {
          if (term.kind === "user") {
            return [`${ident(term.column)} = auth.user_id()`];
          }

          const [cte, query] =
            term.kind === "members"
              ? [
                  cteName("by", term.check),
                  source.members?.(entry.instance, entry.block, term.check),
                ]
              : [
                  cteName("readers", term.key),
                  source.readers(entry.instance, entry.block, term.key),
                ];

          if (query === undefined) {
            return [];
          }

          ctes[cte] = query;

          return [`${ident(term.column)} IN ${cte}`];
        },
      ),
    );

    if (terms.size === 0) {
      throw failure(
        `${entry.key}: no select policy on ${entry.table.qualified} grants reads by a tenant permission under the roles model, by the user's own column or by a membership, so a sync stream can't keep to the rows the user may read`,
      );
    }

    const list = [...terms];

    return list.length === 1 ? list[0]! : `(${list.join(" OR ")})`;
  };

  const filters = new Map<string, string>();

  const filterOf = (key: string, path: readonly string[]): string => {
    const known = filters.get(key);

    if (known !== undefined) {
      return known;
    }

    if (path.includes(key)) {
      throw failure(`the joins loop: ${[...path, key].join(" -> ")}`);
    }

    const entry = resolved.get(key)!;
    const parts = [access(entry), ...conditions(entry, entry.spec.where)];
    const via = entry.spec.via;

    if (via !== undefined) {
      const parent = resolved.get(via.pack);

      if (parent === undefined) {
        throw failure(
          `${key} joins ${via.pack}, which is not a table of the pack`,
        );
      }

      const [[mine, theirs] = []] = Object.entries(via.on);

      if (mine === undefined || theirs === undefined) {
        throw failure(`${key} joins ${via.pack} on no column`);
      }

      const inner = [
        filterOf(via.pack, [...path, key]),
        ...conditions(parent, via.where),
      ].join(" AND ");

      parts.push(
        `${ident(columnOf(entry, mine))} IN (SELECT ${ident(columnOf(parent, theirs))} FROM ${qualifiedIdent(parent.table.qualified)} WHERE ${inner})`,
      );
    }

    const filter = parts.join(" AND ");
    filters.set(key, filter);

    return filter;
  };

  const tables = [...resolved.values()].map((entry): CompiledPackTable => {
    if (!entry.table.types.has("id")) {
      throw failure(
        `${entry.key}: ${entry.table.qualified} has no id column, which PowerSync keys its rows by`,
      );
    }

    const qualified = entry.table.qualified;

    return {
      key: entry.key,
      qualified,
      name: qualified.slice(qualified.indexOf(".") + 1),
      query: `SELECT * FROM ${qualifiedIdent(qualified)} WHERE ${filterOf(entry.key, [])}`,
      columns: entry.table.types,
      logical: entry.table.columns,
    };
  });

  return {
    name: pack.name,
    parameters,
    with: Object.fromEntries(
      Object.entries(ctes).toSorted(([a], [b]) => byCodePoint(a, b)),
    ),
    tables,
  };
}
