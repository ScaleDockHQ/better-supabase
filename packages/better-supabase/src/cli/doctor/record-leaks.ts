import type { DoctorContext, FindingInput, Rule } from "./rules.ts";

import { ownershipFiles, writtenByBlocks } from "../sql-layout.ts";

/**
 * Finds `security definer` PL/pgSQL functions that answer a caller without
 * access differently for another organization's record than for an id that
 * doesn't exist (BS125), from SQL text. The repo's block ratchet reads the same
 * function over the rendered block SQL.
 */

/** How the function tells a foreign record from a missing one. */
export type RecordLeakKind =
  /** A missing id raises not-found; a foreign one reaches a 42501 raise. */
  | "not-found-then-forbidden"
  /** A missing id returns quietly; a foreign one reaches a 42501 raise. */
  | "return-then-forbidden"
  /**
   * A missing id and a foreign one both raise not-found, with the same SQLSTATE
   * but a different hint or message.
   */
  | "not-found-then-other-not-found";

export interface RecordLeak {
  readonly schema: string;
  readonly name: string;
  /** The argument types, e.g. `uuid, numeric`. */
  readonly signature: string;
  readonly kind: RecordLeakKind;
  /** What a caller without access gets for a missing id. */
  readonly missing: string;
  /** What the same caller gets for another organization's record. */
  readonly foreign: string;
  /** Where the `create function` statement starts in the SQL. */
  readonly at: number;
}

export interface RecordLeakOptions {
  /**
   * Whether `authenticated` may execute `schema.name`, from the database. When
   * it answers `undefined`, the grants and revokes in the SQL decide.
   */
  readonly callable?: (schema: string, name: string) => boolean | undefined;
}

interface Argument {
  readonly name: string;
  readonly type: string;
}

interface ParsedFunction {
  readonly schema: string;
  readonly name: string;
  readonly args: readonly Argument[];
  readonly language: string;
  readonly definer: boolean;
  readonly body: string;
  /** Where the `create function` statement starts in the SQL. */
  readonly at: number;
}

/** A raise or a return, with the condition of the `if` it opens. */
interface BodyEvent {
  readonly kind: "raise" | "return";
  readonly condition: string;
  readonly code: string;
  readonly hint: string;
  readonly text: string;
  /** Where the statement starts in the body. */
  readonly at: number;
}

const NAME = String.raw`(?:"[^"]+"|[A-Za-z_][\w$]*)`;

const CREATE = new RegExp(
  String.raw`\bcreate\s+(?:or\s+replace\s+)?function\s+(${NAME})(?:\s*\.\s*(${NAME}))?\s*\(`,
  "gi",
);

const unquote = (name: string): string =>
  name.startsWith('"') ? name.slice(1, -1) : name.toLowerCase();

/** A dollar-quote tag, `$$` or `$name$`. */
const DOLLAR = /^\$(?:[A-Za-z_][\w]*)?\$/;

/**
 * `text` with the contents of string literals, dollar-quoted strings and
 * comments replaced by spaces, so keyword searches skip them and indexes still
 * line up.
 */
function masked(text: string): string {
  let out = "";
  let index = 0;

  while (index < text.length) {
    const char = text[index]!;
    const next = text[index + 1];

    const tag =
      char === "$" ? DOLLAR.exec(text.slice(index, index + 64)) : null;

    if (char === "'") {
      // An E'...' string escapes a quote with a backslash.
      const escapes =
        /[eE]/.test(text[index - 1] ?? "") &&
        !/[\w$]/.test(text[index - 2] ?? "");

      let end = index + 1;

      while (end < text.length) {
        if (escapes && text[end] === "\\") {
          end += 2;
        } else if (text[end] === "'" && text[end + 1] === "'") {
          end += 2;
        } else if (text[end] === "'") {
          break;
        } else {
          end += 1;
        }
      }

      out += `'${" ".repeat(Math.max(0, Math.min(end, text.length) - index - 1))}'`;
      index = end + 1;
    } else if (char === '"') {
      // A quoted identifier keeps its text; a quote inside it starts nothing.
      const end = text.indexOf('"', index + 1);
      const stop = end === -1 ? text.length : end + 1;

      out += text.slice(index, stop);
      index = stop;
    } else if (tag !== null && !/[\w$]/.test(text[index - 1] ?? "")) {
      // A dollar-quoted string keeps its tags, so a function body is still
      // found, and hides its contents from a search over the whole file.
      const end = text.indexOf(tag[0], index + tag[0].length);
      const stop = end === -1 ? text.length : end + tag[0].length;
      const inner = text.slice(index + tag[0].length, end === -1 ? stop : end);

      // A `do` block's body runs as SQL, so its own strings are masked and
      // its statements stay readable.
      const statements = /\bdo\s*$/i.test(
        text.slice(Math.max(0, index - 16), index),
      );

      out += `${tag[0]}${statements ? masked(inner) : inner.replaceAll(/[^\n]/g, " ")}${end === -1 ? "" : tag[0]}`;
      index = stop;
    } else if (char === "-" && next === "-") {
      const end = text.indexOf("\n", index);
      const stop = end === -1 ? text.length : end;

      out += " ".repeat(stop - index);
      index = stop;
    } else if (char === "/" && next === "*") {
      const end = text.indexOf("*/", index + 2);
      const stop = end === -1 ? text.length : end + 2;

      out += text.slice(index, stop).replaceAll(/[^\n]/g, " ");
      index = stop;
    } else {
      out += char;
      index += 1;
    }
  }

  return out.slice(0, text.length);
}

/** The index after the parenthesis that closes the one before `start`. */
function closing(text: string, start: number): number {
  let depth = 1;
  let index = start;

  while (index < text.length && depth > 0) {
    const char = text[index];

    if (char === "(") {
      depth += 1;
    } else if (char === ")") {
      depth -= 1;
    }

    index += 1;
  }

  return index;
}

/** `text` split on commas outside parentheses. */
function topLevel(text: string, separator: RegExp): string[] {
  const parts: string[] = [];
  let depth = 0;
  let last = 0;

  for (let index = 0; index < text.length; index += 1) {
    const char = text[index];

    if (char === "(") {
      depth += 1;
    } else if (char === ")") {
      depth -= 1;
    } else if (depth === 0) {
      separator.lastIndex = index;
      const match = separator.exec(text);

      if (match?.index === index) {
        parts.push(text.slice(last, index));
        last = index + match[0].length;
        index = last - 1;
      }
    }
  }

  parts.push(text.slice(last));

  return parts.map((part) => part.trim()).filter((part) => part !== "");
}

const MODES = new Set(["in", "out", "inout", "variadic"]);

function argumentsOf(text: string): Argument[] {
  return topLevel(text, /,/y).flatMap((part): Argument[] => {
    const plain = part.replace(/\s+(?:default\b|=)[\s\S]*$/i, "").trim();
    const words = plain.split(/\s+/);

    if (MODES.has(words[0]!.toLowerCase())) {
      words.shift();
    }

    if (words.length < 2) {
      return [{ name: "", type: words.join(" ").toLowerCase() }];
    }

    return [
      {
        name: unquote(words[0]!),
        type: words.slice(1).join(" ").toLowerCase(),
      },
    ];
  });
}

/** Every `create function` statement with a dollar-quoted body in `sql`. */
function parseFunctions(sql: string): ParsedFunction[] {
  const plain = masked(sql);
  const functions: ParsedFunction[] = [];

  for (const match of plain.matchAll(CREATE)) {
    const open = match.index + match[0].length;
    const close = closing(plain, open);
    const rest = plain.slice(close);
    const at = /\bas\s+(\$[A-Za-z_]*\$)/i.exec(rest);

    if (at === null) {
      continue;
    }

    // The attributes before `as`, then the body, then the attributes after it.
    const tag = at[1]!;
    const start = close + at.index + at[0].length;
    const end = sql.indexOf(tag, start);

    if (end === -1) {
      continue;
    }

    const body = sql.slice(start, end);
    const semicolon = plain.indexOf(";", end + tag.length);

    const tail = plain.slice(
      end + tag.length,
      semicolon === -1 ? undefined : semicolon,
    );

    const attributes = `${rest.slice(0, at.index)} ${tail}`;
    const [first, second] = [match[1]!, match[2]];

    functions.push({
      schema: second === undefined ? "public" : unquote(first),
      name: unquote(second ?? first),
      args: argumentsOf(sql.slice(open, close - 1)),
      language: (
        /\blanguage\s+'?(\w+)/i.exec(attributes)?.[1] ?? ""
      ).toLowerCase(),
      definer: /\bsecurity\s+definer\b/i.test(attributes),
      body,
      at: match.index,
    });
  }

  return functions;
}

/** Calls that read the session or shape a value, not the caller's access. */
const NEUTRAL_CALLS = new Set([
  "coalesce",
  "nullif",
  "greatest",
  "least",
  "lower",
  "upper",
  "btrim",
  "trim",
  "length",
  "char_length",
  "array_length",
  "cardinality",
  "jsonb_typeof",
  "jsonb_array_length",
  "num_nulls",
  "num_nonnulls",
  "now",
  "auth.uid",
  "auth.role",
  "auth.jwt",
  "current_setting",
  "better_supabase.actor_may_write",
]);

const KEYWORDS = new Set([
  "not",
  "and",
  "or",
  "in",
  "any",
  "all",
  "array",
  "select",
  "case",
  "when",
  "then",
  "is",
  "distinct",
  "from",
  "values",
  "row",
  "cast",
]);

const CALL = new RegExp(String.raw`(${NAME}(?:\s*\.\s*${NAME})?)\s*\(`, "g");

/**
 * True when `condition` asks about the caller's access: it calls a function
 * other than a session or value helper, or reads a table with `exists`.
 */
function asksAccess(condition: string): boolean {
  if (/\bexists\s*\(/i.test(condition)) {
    return true;
  }

  for (const match of condition.matchAll(CALL)) {
    const name = match[1]!
      .split(".")
      .map((part) => unquote(part.trim()))
      .join(".");

    if (!KEYWORDS.has(name) && !NEUTRAL_CALLS.has(name)) {
      return true;
    }
  }

  return false;
}

/**
 * True when `condition` only asks whether the caller is signed in, as in `v_me
 * is null` or `auth.uid() is null`: every signed-in caller gets past it, so it
 * settles nothing about a record of another organization.
 */
function asksSignedIn(condition: string): boolean {
  return /^\s*\(?\s*(?:\(\s*select\s+)?(?:auth\.uid\s*\(\s*\)|v_[a-z_]+)\s*\)?\s+is\s+null\s*\)?\s*$/i.test(
    condition,
  );
}

/** True when `condition` only asks whether a lookup found nothing. */
function asksMissing(condition: string): boolean {
  const terms = topLevel(condition.trim(), /\s+(?:or|and)\s+/iy);

  return (
    terms.length > 0 &&
    terms.every((term) => {
      const bare = term.replaceAll(/^\(+|\)+$/g, "").trim();

      return (
        /^not\s+found$/i.test(bare) ||
        new RegExp(
          String.raw`^${NAME}(?:\s*\.\s*${NAME})*\s+is\s+null$`,
          "i",
        ).test(bare)
      );
    })
  );
}

/** True when `condition` names one of `args`, as `fn.arg` or `arg`. */
function namesArgument(
  condition: string,
  fn: string,
  args: readonly Argument[],
): boolean {
  return args.some((arg) => {
    if (arg.name === "") {
      return false;
    }

    const name = String.raw`(?:\b${fn}\s*\.\s*"?${arg.name}"?|(?<![\w."])"?${arg.name}"?)(?![\w"])`;

    // An argument compared with text literals picks a permission or a mode,
    // as in `case when fn.action in ('submit', 'return') then ...`; it doesn't
    // name the organization the check runs in.
    const scoped = condition.replaceAll(
      new RegExp(
        String.raw`${name}\s*(?:(?:=|<>|!=)\s*'[^']*'|(?:not\s+)?in\s*\(\s*'[^)]*\))`,
        "gi",
      ),
      "",
    );

    return new RegExp(name, "i").test(scoped);
  });
}

/** `args` without the ones in `drop`. */
const without = (
  args: readonly Argument[],
  drop: readonly Argument[],
): Argument[] => args.filter((arg) => !drop.includes(arg));

/**
 * The arguments of `fn` that `lookup` compares with an `id` column: the record
 * ids, as against an organization the caller passes to scope the lookup.
 */
function recordIds(lookup: string, fn: ParsedFunction): Argument[] {
  return fn.args.filter(
    (arg) =>
      arg.name !== "" &&
      new RegExp(
        String.raw`(?<![\w$])"?id"?\s*(?:=|in|=\s*any)\s*\(?\s*(?:"?${fn.name}"?\s*\.\s*)?"?${arg.name}"?(?![\w"])`,
        "i",
      ).test(lookup),
  );
}

/**
 * True when the outer `where` clause of the last `select ... into` in `lookup`
 * asks about the caller's access. A `where` inside a subquery doesn't count.
 */
function filtersAccess(lookup: string): boolean {
  const statement = [
    ...lookup.matchAll(/\bselect\b[\s\S]*?\binto\b[\s\S]*?;/gi),
  ].at(-1)?.[0];

  if (statement === undefined) {
    return false;
  }

  let depth = 0;

  for (const match of statement.matchAll(/[()]|\bwhere\b/gi)) {
    if (match[0] === "(") {
      depth += 1;
    } else if (match[0] === ")") {
      depth -= 1;
    } else if (depth === 0) {
      const clause = statement.slice(match.index + match[0].length);

      return asksAccess(clause) || ownsRow(clause);
    }
  }

  return false;
}

/**
 * True when a `where` clause keeps only the caller's own rows, as in `x.user_id
 * = auth.uid()`. A comparison inside a subquery that reads a table doesn't
 * count: it filters that table's rows, not the looked-up one.
 */
function ownsRow(clause: string): boolean {
  let outer = "";
  let depth = 0;
  let start = 0;

  for (let index = 0; index < clause.length; index += 1) {
    const char = clause[index];

    if (char === "(") {
      if (depth === 0) {
        outer += clause.slice(start, index);
        start = index;
      }

      depth += 1;
    } else if (char === ")" && depth > 0) {
      depth -= 1;

      if (depth === 0) {
        const group = clause.slice(start, index + 1);

        outer += /^\(\s*select\b[\s\S]*\bfrom\b/i.test(group) ? "()" : group;
        start = index + 1;
      }
    }
  }

  outer += clause.slice(start);

  const uid = String.raw`\(?\s*(?:select\s+)?auth\.uid\s*\(\s*\)\s*\)?`;

  return new RegExp(String.raw`=\s*${uid}|${uid}\s*=`, "i").test(outer);
}

/** The raises and returns that open an `if` or `elsif` branch, in order. */
function eventsOf(body: string): BodyEvent[] {
  const plain = masked(body);
  const events: BodyEvent[] = [];
  const statements = /\b(raise\s+exception|return)\b[^;]*;/gi;

  for (const match of plain.matchAll(statements)) {
    // The statement opens a branch when the text since the previous statement
    // ends in `if <condition> then` (or `elsif`).
    const before = plain.slice(0, match.index);
    const since = before.slice(before.lastIndexOf(";") + 1);
    const last = [...since.matchAll(/\b(?:if|elsif)\b/gi)].at(-1);

    if (last === undefined) {
      continue;
    }

    const branch = /^([\s\S]*?)\bthen\s*$/i.exec(
      since.slice(last.index + last[0].length),
    );

    if (branch === null) {
      continue;
    }

    const condition = branch[1]!;

    const text = body.slice(match.index, match.index + match[0].length);
    const raise = match[1]!.toLowerCase() !== "return";

    events.push({
      kind: raise ? "raise" : "return",
      condition,
      code: raise
        ? (/\berrcode\s*=\s*'([^']+)'/i.exec(text)?.[1]?.toUpperCase() ??
          "P0001")
        : "",
      hint: raise ? (/\bhint\s*=\s*'([^']+)'/i.exec(text)?.[1] ?? "") : "",
      text: text.replaceAll(/\s+/g, " "),
      at: match.index,
    });
  }

  return events;
}

const isNotFound = (event: BodyEvent): boolean =>
  event.kind === "return" ||
  event.code === "P0002" ||
  event.hint.endsWith("NOT_FOUND");

/**
 * When `event`, a refusal, sits in a branch that only a caller with some access
 * enters, and the outer branch then answers everyone else (`if not <write> then
 * if <read> then raise ...; end if; raise <not found>; end if;`), the answer a
 * caller without access gets: the code and hint of that raise, or the return.
 */
function fallbackOf(fn: ParsedFunction, event: BodyEvent): string | undefined {
  const text = fallbackStatement(fn, event);

  if (text === undefined) {
    return undefined;
  }

  if (/^return\b/i.test(text)) {
    return text.replaceAll(/\s+/g, " ").replace(/;$/, "");
  }

  const code =
    /\berrcode\s*=\s*'([^']+)'/i.exec(text)?.[1]?.toUpperCase() ?? "P0001";

  const hint = /\bhint\s*=\s*'([^']+)'/i.exec(text)?.[1] ?? "";

  return `${code}${hint === "" ? "" : ` ${hint}`}`;
}

/**
 * The statement right after the `if` of a raise or return that only a caller
 * who passes an access check reaches: what everyone else gets.
 */
function fallbackStatement(
  fn: ParsedFunction,
  event: BodyEvent,
): string | undefined {
  if (!asksAccess(event.condition) || /^\s*not\b/i.test(event.condition)) {
    return undefined;
  }

  const after =
    /^[^;]*;\s*end\s+if\s*;\s*(raise\s+exception\b[^;]*;|return\b[^;]*;)/i.exec(
      masked(fn.body).slice(event.at),
    );

  if (after === null) {
    return undefined;
  }

  const end = event.at + after[0].length;

  return fn.body.slice(end - after[1]!.length, end);
}

/** `fallbackOf` with the raise's message, as `answerText` gives it. */
function fallbackText(
  fn: ParsedFunction,
  event: BodyEvent,
): string | undefined {
  const text = fallbackStatement(fn, event);

  if (text === undefined || !/^raise\b/i.test(text)) {
    return undefined;
  }

  return answerText({
    kind: "raise",
    condition: "",
    code:
      /\berrcode\s*=\s*'([^']+)'/i.exec(text)?.[1]?.toUpperCase() ?? "P0001",
    hint: /\bhint\s*=\s*'([^']+)'/i.exec(text)?.[1] ?? "",
    text,
    at: 0,
  });
}

const answerOf = (event: BodyEvent): string =>
  event.kind === "return"
    ? event.text.replace(/;$/, "")
    : `${event.code}${event.hint === "" ? "" : ` ${event.hint}`}`;

/** A raise's SQLSTATE, hint and message, as a caller reads them. */
function answerText(event: BodyEvent): string {
  const message = /^raise\s+exception\s+'((?:[^']|'')*)'/i.exec(
    event.text,
  )?.[1];

  return `${answerOf(event)}${message === undefined ? "" : ` "${message}"`}`;
}

/** The leak of one function, or `undefined` when it has none. */
function leakOf(fn: ParsedFunction): RecordLeak | undefined {
  const plain = masked(fn.body);
  let missing: BodyEvent | undefined;
  let lookupArgs: readonly Argument[] = [];
  let previous = 0;

  for (const event of eventsOf(fn.body)) {
    if (event.hint.includes("READ_ONLY")) {
      previous = event.at;
      continue;
    }

    if (missing === undefined) {
      if (
        asksAccess(event.condition) ||
        (event.kind === "raise" &&
          event.code === "42501" &&
          !asksSignedIn(event.condition))
      ) {
        // The caller's access is settled before any lookup.
        return undefined;
      }

      if (isNotFound(event) && asksMissing(event.condition)) {
        const lookup = plain.slice(previous, event.at);

        if (!filtersAccess(lookup)) {
          missing = event;
          // The arguments the lookup reads are the record's id, not an
          // organization the caller names.
          lookupArgs = recordIds(lookup, fn);
        }

        // Otherwise the lookup only finds a record the caller may use, so a
        // foreign one answers as missing; a later lookup may still leak.
      }

      previous = event.at;
      continue;
    }

    const hides =
      isNotFound(event) &&
      (event.kind === "raise"
        ? !asksMissing(event.condition)
        : asksAccess(event.condition));

    if (hides) {
      // A readable-or-missing check: the foreign record answers as missing,
      // unless it raises another not-found than a missing id gets.
      if (
        event.kind === "raise" &&
        missing.kind === "raise" &&
        event.code === missing.code &&
        answerText(event) !== answerText(missing) &&
        // A raise only a reader reaches, with the missing answer after it
        // for everyone else, still hides the record.
        fallbackText(fn, event) !== answerText(missing)
      ) {
        return {
          schema: fn.schema,
          name: fn.name,
          signature: fn.args.map((arg) => arg.type).join(", "),
          kind: "not-found-then-other-not-found",
          missing: answerText(missing),
          foreign: answerText(event),
          at: fn.at,
        };
      }

      return undefined;
    }

    if (event.kind !== "raise" || event.code !== "42501") {
      continue;
    }

    // A refusal only a reader reaches hides the record when everyone else
    // gets the missing answer; another answer tells the two apart.
    const fallback = fallbackOf(fn, event);

    if (fallback === answerOf(missing)) {
      continue;
    }

    if (namesArgument(event.condition, fn.name, without(fn.args, lookupArgs))) {
      // The guard checks an organization the caller passes.
      return undefined;
    }

    return {
      schema: fn.schema,
      name: fn.name,
      signature: fn.args.map((arg) => arg.type).join(", "),
      kind:
        missing.kind === "return"
          ? "return-then-forbidden"
          : "not-found-then-forbidden",
      missing: answerOf(missing),
      foreign: fallback ?? answerOf(event),
      at: fn.at,
    };
  }

  return undefined;
}

/**
 * Whether the grants and revokes in `sql` leave `authenticated` able to run
 * `schema.name`: a grant to it or to `public` says yes, a revoke from either
 * says no, and no statement leaves the default privileges, which grant it.
 */
function grantedInSql(sql: string): (schema: string, name: string) => boolean {
  const granted = new Set<string>();
  const revoked = new Set<string>();
  const plain = masked(sql);

  const statement = new RegExp(
    String.raw`\b(grant|revoke)\s+(?:all|execute)(?:\s+privileges)?\s+on\s+function\s+(${NAME})(?:\s*\.\s*(${NAME}))?\s*\([^)]*\)\s+(?:to|from)\s+([^;]+);`,
    "gi",
  );

  for (const match of plain.matchAll(statement)) {
    const [, verb, first, second, roles] = match;
    const key = `${second === undefined ? "public" : unquote(first!)}.${unquote(second ?? first!)}`;

    const names = roles!
      .split(",")
      .map((role) => unquote(role.trim().split(/\s+/)[0]!));

    if (names.some((role) => role === "authenticated" || role === "public")) {
      (verb!.toLowerCase() === "grant" ? granted : revoked).add(key);
    }
  }

  return (schema, name) => {
    const key = `${schema}.${name}`;

    return granted.has(key) || !revoked.has(key);
  };
}

/**
 * The functions in `sql` that tell another organization's record from a missing
 * one: PL/pgSQL, `security definer`, executable by `authenticated`, with a
 * `uuid` argument, where a pure not-found check (a raise with `P0002` or a
 * `*_NOT_FOUND` hint, or a return) comes before a `42501` raise on the caller's
 * access, with no check between that answers a caller without access as
 * missing.
 *
 * Not reported: SQL-language and `security invoker` functions (RLS hides the
 * row), a function whose guard checks an organization the caller passes as an
 * argument, and a function that settles the caller's access before its lookup.
 */
export function recordLeaks(
  sql: string,
  options: RecordLeakOptions = {},
): RecordLeak[] {
  const fromSql = grantedInSql(sql);
  const seen = new Set<string>();
  const leaks: RecordLeak[] = [];

  // The last definition of an overload in the SQL is the one that stands.
  for (const fn of parseFunctions(sql).toReversed()) {
    const key = `${fn.schema}.${fn.name}(${fn.args.map((arg) => arg.type).join(",")})`;

    if (seen.has(key)) {
      continue;
    }

    seen.add(key);

    if (
      fn.language !== "plpgsql" ||
      !fn.definer ||
      !fn.args.some((arg) => /^uuid(?:\[\])?$/.test(arg.type))
    ) {
      continue;
    }

    const callable =
      options.callable?.(fn.schema, fn.name) ?? fromSql(fn.schema, fn.name);

    if (!callable) {
      continue;
    }

    const leak = leakOf(fn);

    if (leak !== undefined) {
      leaks.push(leak);
    }
  }

  return leaks.toReversed();
}

const DROP = /\bdrop\s+function\s+(?:if\s+exists\s+)?([^;]*)/gi;

const DROPPED = new RegExp(
  String.raw`^\s*(${NAME})(?:\s*\.\s*(${NAME}))?\s*(?:\(([\s\S]*)\))?`,
  "i",
);

const TYPE_NAMES: Readonly<Record<string, string>> = {
  int: "integer",
  int4: "integer",
  int8: "bigint",
  int2: "smallint",
  bool: "boolean",
  float8: "double precision",
  float4: "real",
  decimal: "numeric",
  varchar: "character varying",
  timestamptz: "timestamp with time zone",
  "timestamp without time zone": "timestamp",
  timetz: "time with time zone",
  "time without time zone": "time",
};

/** A type as one spelling: lower case, no modifiers, no `pg_catalog.`. */
function normalType(type: string): string {
  const plain = type
    .replaceAll('"', "")
    .replaceAll(/\([^)]*\)/g, "")
    .replaceAll(/\s*\[\s*\]/g, "[]")
    .replaceAll(/\s+/g, " ")
    .trim()
    .toLowerCase()
    .replace(/^pg_catalog\./, "");

  const array = plain.endsWith("[]") ? "[]" : "";
  const base = array === "" ? plain : plain.slice(0, -2);

  return `${TYPE_NAMES[base] ?? base}${array}`;
}

/** One statement that creates or drops a function. */
interface Definition {
  readonly at: number;
  readonly name: string;
  /**
   * The argument types; `undefined` for a drop without a list, which names
   * every overload. A dropped argument may still carry its name.
   */
  readonly args: readonly string[] | undefined;
  readonly defined: boolean;
}

/** Whether `statement` creates or drops the overload `name(types)`. */
function touches(
  statement: Definition,
  name: string,
  types: readonly string[],
): boolean {
  return (
    statement.name === name &&
    (statement.args === undefined ||
      (statement.args.length === types.length &&
        statement.args.every(
          (arg, index) =>
            arg === types[index] || arg.endsWith(` ${types[index]}`),
        )))
  );
}

/**
 * The overloads one `drop function` statement names: it may list several, each
 * with or without its argument types.
 */
function droppedBy(list: string, at: number): Definition[] {
  return topLevel(list, /,/y).flatMap((part): Definition[] => {
    const match = DROPPED.exec(part);

    if (match === null) {
      return [];
    }

    return [
      {
        at,
        name:
          match[2] === undefined
            ? `public.${unquote(match[1]!)}`
            : `${unquote(match[1]!)}.${unquote(match[2])}`,
        args:
          match[3] === undefined
            ? undefined
            : topLevel(match[3], /,/y).map((arg) =>
                normalType(arg.replace(/^(?:in|out|inout|variadic)\s+/i, "")),
              ),
        defined: false,
      },
    ];
  });
}

/** The statements in `sql` that create or drop a function, in order. */
function definitionsIn(sql: string): Definition[] {
  const plain = masked(sql);

  return [
    ...parseFunctions(sql).map((fn): Definition => ({
      at: fn.at,
      name: `${fn.schema}.${fn.name}`,
      args: fn.args.map((arg) => normalType(arg.type)),
      defined: true,
    })),
    ...[...plain.matchAll(DROP)].flatMap((match) =>
      droppedBy(match[1]!, match.index),
    ),
  ].toSorted((a, b) => a.at - b.at);
}

const HELP =
  "Load the record's organization, then answer a caller who can't read it exactly as for an id that doesn't exist (the same SQLSTATE, hint and message, or the same return), and only then refuse a reader who lacks the write permission.";

/** BS125 over the project's own schema files and migrations. */
function recordLeakFindings(context: DoctorContext): FindingInput[] {
  const all = context.sqlFiles ?? [];
  // Who owns a function comes from the declarative schema files when the
  // project has them, else from the migrations. Every file still counts for
  // whether a definition is live.
  const owners = new Set(ownershipFiles(all));
  const files = [...owners].filter((file) => !writtenByBlocks(file));

  if (files.length === 0) {
    return [];
  }

  // A migration repeats the functions the block files define; the library
  // tracks those itself.
  const blocks = new Set(
    [...owners]
      .filter((file) => writtenByBlocks(file))
      .flatMap((file) => parseFunctions(file.text))
      .map((fn) => `${fn.schema}.${fn.name}`),
  );

  const inventory = new Map(
    (context.snapshot.extras.functionInventory ?? []).map((fn) => [
      `${fn.schema}.${fn.name}`,
      fn.execute.includes("authenticated"),
    ]),
  );

  const fromSql = grantedInSql(files.map((file) => file.text).join("\n;\n"));

  const callable = (schema: string, name: string): boolean =>
    inventory.get(`${schema}.${name}`) ?? fromSql(schema, name);

  const seen = new Set<string>();
  // The statements of the files already read, which are newer than the file
  // being read: the newest definition of an overload is the one the database
  // runs, and a newer drop removes it.
  const newer: Definition[] = [];

  // Schema files come first, then migrations newest first. Every file counts
  // toward which definition is live, whoever wrote it. Only the project's own
  // files among the owners are reported on.
  return all.flatMap((file) => {
    const statements = definitionsIn(file.text);

    if (writtenByBlocks(file) || !owners.has(file)) {
      newer.push(...statements);

      return [];
    }

    const live = (at: number): boolean => {
      const own = statements.find((statement) => statement.at === at);

      const args = own?.args;

      if (args === undefined) {
        return false;
      }

      const { name } = own!;

      return (
        !newer.some((statement) => touches(statement, name, args)) &&
        !statements.some(
          (statement) => statement.at > at && touches(statement, name, args),
        )
      );
    };

    const found = recordLeaks(file.text, { callable }).flatMap(
      (leak): FindingInput[] => {
        const name = `${leak.schema}.${leak.name}`;
        const signature = `${name}(${leak.signature})`;

        if (seen.has(signature) || blocks.has(name) || !live(leak.at)) {
          return [];
        }

        seen.add(signature);

        return [
          {
            message: `${signature} answers a caller who can't read the record's organization with ${leak.missing} for an id that doesn't exist, but with ${leak.foreign} for another organization's record, so the caller learns that the id exists.`,
            target: signature,
            location: {
              file: file.path,
              line: file.text.slice(0, leak.at).split("\n").length,
            },
            object: { kind: "function", schema: leak.schema, name: leak.name },
          },
        ];
      },
    );

    newer.push(...statements);

    return found;
  });
}

export const RECORD_LEAK_RULES: readonly Rule[] = [
  {
    code: "BS125",
    severity: "warning",
    title: "Function tells another organization's record from a missing one",
    description: `A security definer PL/pgSQL function that \`authenticated\` may run takes a uuid, answers a missing record with a not-found raise or a return, and then refuses the caller with 42501 or with another not-found raise (a different hint or message). A caller who can't read the record's organization gets a different answer for another organization's id than for one that doesn't exist. ${HELP}`,
    check: recordLeakFindings,
  },
];
