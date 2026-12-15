import type { CatalogPolicy } from "../config/snapshot.ts";

import { createPolicy } from "./emit/policy.ts";

/** A command a policy applies to. */
export type PolicyCommand = "all" | "select" | "insert" | "update" | "delete";

/**
 * One row level security policy (ADR 0103). `table` is `schema.table`,
 * unquoted; a name without a schema is in `public`. `roles` lists the roles it
 * applies to, `["public"]` when the statement names none.
 */
export interface Policy {
  readonly table: string;
  readonly name: string;
  readonly command: PolicyCommand;
  readonly roles: readonly string[];
  readonly permissive: boolean;
  readonly using: string | null;
  readonly check: string | null;
}

/** What `policy()` takes: only the table and the name are required. */
export interface PolicyInput {
  readonly table: string;
  readonly name: string;
  readonly command?: PolicyCommand;
  readonly roles?: readonly string[];
  readonly permissive?: boolean;
  readonly using?: string | null;
  readonly check?: string | null;
}

/** `name` as the policy is called: modules may pass it already quoted. */
const bareName = (name: string): string =>
  name.length > 1 && name.startsWith('"') && name.endsWith('"')
    ? name.slice(1, -1).replaceAll('""', '"')
    : name;

/**
 * A policy with the defaults Postgres uses: `for all to public`, permissive. A
 * `name` in double quotes is unquoted, so `sqlIdent(name)` works as a name.
 */
export function policy(input: PolicyInput): Policy {
  return {
    table: qualifiedName(input.table),
    name: bareName(input.name),
    command: input.command ?? "all",
    roles: input.roles ?? ["public"],
    permissive: input.permissive ?? true,
    using: input.using ?? null,
    check: input.check ?? null,
  };
}

/** The catalog shape of `policy`, without its table. */
export function catalogPolicy(entry: Policy): CatalogPolicy {
  return {
    name: entry.name,
    command: entry.command,
    roles: entry.roles,
    permissive: entry.permissive,
    using: entry.using,
    check: entry.check,
  };
}

const PLAIN = /^[a-z_][a-z0-9_$]*$/;

/**
 * The Postgres 17 keywords that can't stand bare for a policy, schema or role
 * name: the reserved ones and the type and function names (Appendix C of the
 * Postgres docs). `tests/sql/policy.property.test.ts` renders each one and
 * parses the result with the pinned grammar.
 */
const KEYWORDS: ReadonlySet<string> = new Set(
  "all analyse analyze and any array as asc asymmetric authorization binary both case cast check collate collation column concurrently constraint create cross current_catalog current_date current_role current_schema current_time current_timestamp current_user default deferrable desc distinct do else end except false fetch for foreign freeze from full grant group having ilike in initially inner intersect into is isnull join lateral leading left like limit localtime localtimestamp natural not notnull null offset on only or order outer overlaps placing primary references returning right select session_user similar some symmetric system_user table tablesample then to trailing true union unique user using variadic verbose when where window with".split(
    " ",
  ),
);

/** In a `to` list these name the session's role, so they stay bare there. */
const SESSION_ROLES: ReadonlySet<string> = new Set([
  "current_role",
  "current_user",
  "session_user",
]);

/** `name`, double quoted unless it is a plain lowercase identifier. */
function quoteIdentifier(name: string): string {
  return PLAIN.test(name) && !KEYWORDS.has(name)
    ? name
    : `"${name.replaceAll('"', '""')}"`;
}

/** A role of a `to` list, quoted like a name unless it is the session's role. */
function quoteRole(role: string): string {
  return SESSION_ROLES.has(role) ? role : quoteIdentifier(role);
}

/**
 * `schema.table` quoted for SQL. `table` is unquoted already, as `policy()`
 * stores it, so its case stays.
 */
function quotedTable(table: string): string {
  const parts = table.split(".");

  return (parts.length === 1 ? ["public", ...parts] : parts)
    .map(quoteIdentifier)
    .join(".");
}

function qualifiedName(table: string): string {
  const parts = splitName(table);

  return parts.length === 1 ? `public.${parts[0] ?? ""}` : parts.join(".");
}

/** The parts of a possibly quoted `a.b` name, unquoted. */
function splitName(name: string): string[] {
  const parts: string[] = [];
  let current = "";
  let quoted = false;

  for (let index = 0; index < name.length; index += 1) {
    const char = name[index] ?? "";

    if (quoted) {
      if (char === '"' && name[index + 1] === '"') {
        current += '"';
        index += 1;
      } else if (char === '"') {
        quoted = false;
      } else {
        current += char;
      }
    } else if (char === '"') {
      quoted = true;
    } else if (char === ".") {
      parts.push(current);
      current = "";
    } else if (!/\s/.test(char)) {
      current += char.toLowerCase();
    }
  }

  return [...parts, current];
}

export interface RenderPolicyOptions {
  /** The table as the caller writes it, instead of the quoted `schema.table`. */
  readonly target?: string;
}

/**
 * The `create policy` statement for `entry`, in the layout the block modules
 * use: the header on one line, then `for`, `using` and `with check` on their
 * own lines, ending with a semicolon.
 */
export function renderPolicy(
  entry: Policy,
  options: RenderPolicyOptions = {},
): string {
  return createPolicy({
    name: quoteIdentifier(entry.name),
    table: options.target ?? quotedTable(entry.table),
    permissive: entry.permissive,
    command: entry.command,
    roles: entry.roles.map(quoteRole),
    using: entry.using,
    check: entry.check,
  });
}

export interface MaskOptions {
  /**
   * `"scan"` leaves the text of dollar-quoted bodies as code, so a scan finds
   * the statements a `do` block or a function runs. Default: they are blanked.
   */
  readonly dollarBodies?: "mask" | "scan";
}

const DOLLAR_TAG = /\$(?:[A-Za-z_]\w*)?\$/y;

/**
 * `sql` with the text of comments, string literals, dollar-quoted bodies and
 * quoted identifiers blanked, so a scan for keywords and parentheses can't
 * match inside them. Offsets stay the same; line breaks stay.
 */
export function maskSql(sql: string, options: MaskOptions = {}): string {
  const mode = options.dollarBodies === "scan" ? "scan" : "mask";
  const memo = mode === "scan" ? SCAN_MEMO : MASK_MEMO;
  const held = memo.get(sql);

  if (held !== undefined) {
    return held;
  }

  const masked = maskText(sql, mode);

  // Only recent texts stay: one render masks a module's SQL several times
  // (`getPolicies`, `getGrants`, `guardPolicies`) and then moves on.
  if (sql.length <= MEMO_MAX_CHARS) {
    memo.set(sql, masked);

    const oldest = memo.keys().next();

    if (memo.size > MEMO_ENTRIES && !oldest.done) {
      memo.delete(oldest.value);
    }
  }

  return masked;
}

const MEMO_ENTRIES = 24;
const MEMO_MAX_CHARS = 2_000_000;
const SCAN_MEMO = new Map<string, string>();
const MASK_MEMO = new Map<string, string>();

function maskText(sql: string, mode: "mask" | "scan"): string {
  const special = mode === "scan" ? /--|\/\*|['"]/g : /--|\/\*|['"$]/g;

  const parts: string[] = [];
  let copied = 0;

  const blank = (from: number, to: number, fill = " "): void => {
    const stop = Math.min(to, sql.length);

    if (from < stop) {
      parts.push(
        sql.slice(copied, from),
        sql.slice(from, stop).replaceAll(/[^\n]/g, fill),
      );
      copied = stop;
    }
  };

  let at = 0;

  while (at < sql.length) {
    special.lastIndex = at;
    const match = special.exec(sql);

    if (match === null) {
      break;
    }

    at = match.index;
    const token = match[0];

    if (token === "--") {
      const end = sql.indexOf("\n", at);
      const stop = end === -1 ? sql.length : end;

      blank(at, stop);
      at = stop;
    } else if (token === "/*") {
      let depth = 1;
      let end = at + 2;

      while (end < sql.length && depth > 0) {
        if (sql.startsWith("/*", end)) {
          depth += 1;
          end += 2;
        } else if (sql.startsWith("*/", end)) {
          depth -= 1;
          end += 2;
        } else {
          end += 1;
        }
      }

      blank(at, end);
      at = end;
    } else if (token === "'") {
      const escaped =
        /[eE]/.test(sql[at - 1] ?? "") && !/\w/.test(sql[at - 2] ?? " ");

      let end = at + 1;

      while (end < sql.length) {
        if (escaped && sql[end] === "\\") {
          end += 2;
        } else if (sql[end] === "'" && sql[end + 1] === "'") {
          end += 2;
        } else if (sql[end] === "'") {
          break;
        } else {
          end += 1;
        }
      }

      blank(at + 1, end);
      at = Math.min(end + 1, sql.length);
    } else if (token === '"') {
      let end = at + 1;

      while (end < sql.length) {
        if (sql[end] === '"' && sql[end + 1] === '"') {
          end += 2;
        } else if (sql[end] === '"') {
          break;
        } else {
          end += 1;
        }
      }

      blank(at + 1, end, "_");
      at = Math.min(end + 1, sql.length);
    } else {
      DOLLAR_TAG.lastIndex = at;
      const tag = DOLLAR_TAG.exec(sql)?.[0];

      if (tag !== undefined && !/\w/.test(sql[at - 1] ?? " ")) {
        const close = sql.indexOf(tag, at + tag.length);
        const stop = close === -1 ? sql.length : close;

        blank(at + tag.length, stop);
        at = Math.min(stop + tag.length, sql.length);
      } else {
        at += 1;
      }
    }
  }

  parts.push(sql.slice(copied));

  return parts.join("");
}

/**
 * The `[start, end)` of each statement of masked SQL that starts with
 * `keyword`: from the keyword to the first semicolon outside parentheses.
 */
function keywordRanges(masked: string, keyword: RegExp): [number, number][] {
  const ranges: [number, number][] = [];
  const pattern = new RegExp(keyword.source, "gi");

  for (const match of masked.matchAll(pattern)) {
    let depth = 0;
    let end = masked.length;

    for (let index = match.index; index < masked.length; index += 1) {
      const char = masked[index];

      if (char === "(") {
        depth += 1;
      } else if (char === ")") {
        depth -= 1;
      } else if (char === ";" && depth <= 0) {
        end = index + 1;
        break;
      }
    }

    ranges.push([match.index, end]);
  }

  return ranges;
}

const HEADER =
  /^\s*create\s+policy\s+("(?:[^"]|"")+"|[a-z_][\w$]*)\s+on\s+("(?:[^"]|"")+"|[a-z_][\w$]*)(?:\s*\.\s*("(?:[^"]|"")+"|[a-z_][\w$]*))?/diy;

/** A policy found in a script, with where its statement sits. */
export interface ReadPolicy {
  readonly policy: Policy;
  /** The statement, from `create policy` to its semicolon, as written. */
  readonly statement: string;
  /** The `[start, end)` of the statement in the script. */
  readonly span: readonly [number, number];
}

function clauseBody(
  original: string,
  masked: string,
  keyword: RegExp,
): { readonly at: number; readonly body: string } | "unbalanced" | undefined {
  const match = keyword.exec(masked);

  if (match === null) {
    return undefined;
  }

  const open = match.index + match[0].length - 1;
  const close = closingParen(masked, open);

  return close === -1
    ? "unbalanced"
    : { at: match.index, body: original.slice(open + 1, close) };
}

/** `text` cut at each comma of `masked`, its masked copy. */
function splitAt(text: string, masked: string): string[] {
  const parts: string[] = [];
  let from = 0;

  for (let index = 0; index < masked.length; index += 1) {
    if (masked[index] === ",") {
      parts.push(text.slice(from, index));
      from = index + 1;
    }
  }

  parts.push(text.slice(from));

  return parts;
}

/** The first of `statement`'s clauses that sit at the top level. */
function getStatement(original: string, masked: string): Policy | undefined {
  HEADER.lastIndex = 0;
  const head = HEADER.exec(masked);

  if (head === null) {
    return undefined;
  }

  const raw = (group: number): string => {
    const span = head.indices?.[group];

    return span === undefined ? "" : original.slice(span[0], span[1]);
  };

  const first = raw(2);
  const second = head[3] === undefined ? undefined : raw(3);
  const name = splitName(raw(1)).join(".");

  const table = qualifiedName(
    second === undefined ? first : `${first}.${second}`,
  );

  const using = clauseBody(original, masked, /\busing\s*\(/i);
  const check = clauseBody(original, masked, /\bwith\s+check\s*\(/i);

  if (using === "unbalanced" || check === "unbalanced") {
    return undefined;
  }

  const header = masked.slice(
    head[0].length,
    Math.min(using?.at ?? masked.length, check?.at ?? masked.length),
  );

  const named = /\bfor\s+(all|select|insert|update|delete)\b/i
    .exec(header)?.[1]
    ?.toLowerCase();

  const commands: readonly PolicyCommand[] = [
    "all",
    "select",
    "insert",
    "update",
    "delete",
  ];

  // The roles come from the text, split at the commas the masked text shows,
  // so a quoted role keeps its name and a comma inside it.
  const rolesSpan = /\bto\s+([\s\S]+?);?\s*$/di.exec(header)?.indices?.[1];

  const rolesAt = head[0].length + (rolesSpan?.[0] ?? 0);

  const roles =
    rolesSpan === undefined
      ? undefined
      : splitAt(
          original.slice(rolesAt, head[0].length + rolesSpan[1]),
          masked.slice(rolesAt, head[0].length + rolesSpan[1]),
        );

  return {
    table,
    name,
    command: commands.find((entry) => entry === named) ?? "all",
    roles:
      roles === undefined
        ? ["public"]
        : roles
            .map((role) => splitName(role.trim()).join("."))
            .filter((role) => role !== ""),
    permissive: !/\bas\s+restrictive\b/i.test(header),
    using: using?.body ?? null,
    check: check?.body ?? null,
  };
}

/**
 * Every `create policy` statement of `sql`. Comments, string literals,
 * dollar-quoted bodies and quoted names can't confuse the scan. A statement
 * that isn't a well-formed `create policy` is skipped.
 */
export function getPolicies(sql: string): ReadPolicy[] {
  const masked = maskSql(sql, { dollarBodies: "scan" });
  const found: ReadPolicy[] = [];

  for (const [from, to] of keywordRanges(masked, /\bcreate\s+policy\b/)) {
    const original = sql.slice(from, to);
    const read = getStatement(original, masked.slice(from, to));

    if (read !== undefined) {
      found.push({
        policy: read,
        statement: original.trim(),
        span: [from + (original.length - original.trimStart().length), to],
      });
    }
  }

  return found;
}

/** The policy one `create policy` statement creates. */
export function readPolicy(statement: string): Policy | undefined {
  return getPolicies(statement)[0]?.policy;
}

/** A grant of privileges on a table to roles. */
export interface Grant {
  /** `schema.table`, unquoted. */
  readonly table: string;
  readonly roles: readonly string[];
}

const GRANT =
  /^\s*grant\s+[\s\S]+?\s+on\s+(?:table\s+)?("(?:[^"]|"")+"|[a-z_][\w$]*)(?:\s*\.\s*("(?:[^"]|"")+"|[a-z_][\w$]*))?\s+to\s+([\s\S]+?);?\s*$/di;

/** The table grants of `sql`, read past comments, strings and dollar quotes. */
export function getGrants(sql: string): Grant[] {
  const masked = maskSql(sql, { dollarBodies: "scan" });
  const grants: Grant[] = [];

  for (const [from, to] of keywordRanges(masked, /\bgrant\b/)) {
    const statement = masked.slice(from, to);
    const match = GRANT.exec(statement);

    if (match !== null) {
      const pick = (group: number): string | undefined => {
        const span = match.indices?.[group];

        return span === undefined
          ? undefined
          : sql.slice(from + span[0], from + span[1]);
      };

      const first = pick(1) ?? "";
      const second = pick(2);

      grants.push({
        table: qualifiedName(
          second === undefined ? first : `${first}.${second}`,
        ),
        roles: (match[3] ?? "")
          .split(",")
          .map((role) => role.trim().toLowerCase())
          .filter((role) => role !== ""),
      });
    }
  }

  return grants;
}

/** The index of the `)` that closes the `(` at `open`, or -1. */
export function closingParen(text: string, open: number): number {
  let depth = 0;
  let quote: string | undefined;

  for (let i = open; i < text.length; i += 1) {
    const char = text[i]!;

    if (quote) {
      if (char === quote && text[i + 1] === quote) {
        i += 1;
      } else if (char === quote) {
        quote = undefined;
      }
    } else if (char === "'") {
      quote = char;
    } else if (char === "(") {
      depth += 1;
    } else if (char === ")") {
      depth -= 1;

      if (depth === 0) {
        return i;
      }
    }
  }

  return -1;
}
