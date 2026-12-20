/**
 * Structured SQL statement metadata extraction and owner-based grouping. Pure
 * TypeScript (WinterTC-safe): retains schema, object identity, signature, owner
 * and dependencies for declarative pg-delta layouts and conversion reports.
 */

import type { StructuredSqlGroup } from "./structured-groups.ts";

import {
  groupStatementsByOwner,
  routineFamilyOf,
} from "./structured-groups.ts";

export { groupStatementsByOwner, routineFamilyOf, type StructuredSqlGroup };

export type SqlObjectKind =
  | "schema"
  | "table"
  | "view"
  | "function"
  | "procedure"
  | "type"
  | "domain"
  | "sequence"
  | "index"
  | "policy"
  | "trigger"
  | "grant"
  | "revoke"
  | "constraint"
  | "comment"
  | "extension"
  | "event_trigger"
  | "other";

export interface SqlStatementMeta {
  readonly schema: string;
  readonly kind: SqlObjectKind;
  readonly identity: string;
  readonly name: string;
  readonly signature?: string;
  readonly owner?: string;
  readonly family?: string;
  readonly dependencies: readonly string[];
  readonly sql: string;
}

const UNQUOTE = (ident: string): string =>
  ident.startsWith('"') && ident.endsWith('"')
    ? ident.slice(1, -1).replaceAll('""', '"')
    : ident.toLowerCase();

const IDENT = String.raw`(?:"(?:[^"]|"")+"|[a-zA-Z_][a-zA-Z0-9_$]*)`;
const QUALIFIED = String.raw`(?:(${IDENT})\.)?(${IDENT})`;

function parseQualified(
  schemaRaw: string | undefined,
  nameRaw: string,
  defaultSchema: string,
): { readonly schema: string; readonly name: string } {
  return {
    schema: schemaRaw === undefined ? defaultSchema : UNQUOTE(schemaRaw),
    name: UNQUOTE(nameRaw),
  };
}

/**
 * Splits a SQL document into top-level statements while preserving leading
 * comments and never splitting inside single-quoted strings, double-quoted
 * identifiers, line comments, block comments, or dollar-quoted bodies.
 */
export function splitSqlWithComments(sql: string): readonly string[] {
  const statements: string[] = [];
  let start = 0;
  let i = 0;
  const len = sql.length;

  while (i < len) {
    const ch = sql[i]!;
    const next = sql[i + 1];

    if (ch === "-" && next === "-") {
      const nl = sql.indexOf("\n", i + 2);
      i = nl === -1 ? len : nl + 1;
      continue;
    }

    if (ch === "/" && next === "*") {
      let depth = 1;
      i += 2;

      while (i < len && depth > 0) {
        if (sql[i] === "/" && sql[i + 1] === "*") {
          depth += 1;
          i += 2;
        } else if (sql[i] === "*" && sql[i + 1] === "/") {
          depth -= 1;
          i += 2;
        } else {
          i += 1;
        }
      }

      continue;
    }

    if (ch === "'") {
      i += 1;

      while (i < len) {
        if (sql[i] === "'") {
          if (sql[i + 1] === "'") {
            i += 2;
            continue;
          }

          i += 1;
          break;
        }

        i += 1;
      }

      continue;
    }

    if (ch === '"') {
      i += 1;

      while (i < len) {
        if (sql[i] === '"') {
          if (sql[i + 1] === '"') {
            i += 2;
            continue;
          }

          i += 1;
          break;
        }

        i += 1;
      }

      continue;
    }

    if (ch === "$") {
      const tagMatch = /^\$[a-zA-Z0-9_]*\$/.exec(sql.slice(i));

      if (tagMatch !== null) {
        const tag = tagMatch[0];
        const close = sql.indexOf(tag, i + tag.length);
        i = close === -1 ? len : close + tag.length;
        continue;
      }
    }

    if (ch === ";") {
      const piece = sql.slice(start, i + 1).trim();

      if (piece.length > 0) {
        statements.push(piece);
      }

      start = i + 1;
      i += 1;
      continue;
    }

    i += 1;
  }

  const tail = sql.slice(start).trim();

  if (tail.length > 0) {
    statements.push(tail);
  }

  return statements;
}

/** Strips leading line and block comments to inspect the SQL verb. */
function stripLeadingComments(statement: string): string {
  let text = statement.trimStart();

  while (text.length > 0) {
    if (text.startsWith("--")) {
      const nl = text.indexOf("\n");
      text = nl === -1 ? "" : text.slice(nl + 1).trimStart();
      continue;
    }

    if (text.startsWith("/*")) {
      const close = text.indexOf("*/");
      text = close === -1 ? "" : text.slice(close + 2).trimStart();
      continue;
    }

    break;
  }

  return text;
}

/**
 * Normalizes a routine parameter list to its type signature (no
 * names/defaults).
 */
function normalizeArgTypes(rawArgs: string): string {
  const trimmed = rawArgs.trim();

  if (trimmed === "") {
    return "";
  }

  const parts: string[] = [];
  let depth = 0;
  let quoted = false;
  let current = "";

  for (const ch of trimmed) {
    if (ch === "'") {
      quoted = !quoted;
      current += ch;
      continue;
    }

    if (!quoted) {
      if (ch === "(") {
        depth += 1;
      } else if (ch === ")") {
        depth -= 1;
      } else if (ch === "," && depth === 0) {
        parts.push(current.trim());
        current = "";
        continue;
      }
    }

    current += ch;
  }

  if (current.trim().length > 0) {
    parts.push(current.trim());
  }

  return parts
    .map((param) => {
      // Strip leading mode keywords and trailing default clause.
      const withoutDefault = param
        .replace(/\s+(?:default|=)\s+[\s\S]*$/i, "")
        .replace(/^(?:in|out|inout|variadic)\s+/i, "")
        .trim();

      // If multiple tokens exist and the first is a parameter name, drop it unless
      // it is a multi-word SQL type like "double precision" or "character varying".
      const tokens = withoutDefault.split(/\s+/);

      if (tokens.length >= 2) {
        const first = tokens[0]!.toLowerCase();

        const multiWordTypes = new Set([
          "double",
          "character",
          "timestamp",
          "time",
          "bit",
          "unsigned",
          "setof",
        ]);

        if (!multiWordTypes.has(first)) {
          return tokens
            .slice(1)
            .join(" ")
            .toLowerCase()
            .replaceAll(/\s+/g, " ");
        }
      }

      return withoutDefault.toLowerCase().replaceAll(/\s+/g, " ");
    })
    .join(",");
}

/** Extracts the balanced parenthesized argument list starting at `openIndex`. */
function extractParenList(text: string, openIndex: number): string {
  let depth = 0;
  let quoted = false;

  for (let i = openIndex; i < text.length; i += 1) {
    const ch = text[i]!;

    if (ch === "'") {
      quoted = !quoted;
      continue;
    }

    if (!quoted) {
      if (ch === "(") {
        depth += 1;
      } else if (ch === ")") {
        depth -= 1;

        if (depth === 0) {
          return text.slice(openIndex + 1, i);
        }
      }
    }
  }

  return "";
}

const REF_PATTERN = new RegExp(String.raw`\breferences\s+${QUALIFIED}`, "giu");

const EXEC_FN_PATTERN = new RegExp(
  String.raw`\bexecute\s+(?:function|procedure)\s+${QUALIFIED}\s*\(`,
  "giu",
);

const FROM_JOIN_PATTERN = new RegExp(
  String.raw`\b(?:from|join|into|update)\s+(?:only\s+)?(${IDENT})\.(${IDENT})\b`,
  "giu",
);

/** Extracts referenced object identities from a SQL statement. */
function extractDependencies(
  bare: string,
  selfIdentity: string,
  owner: string | undefined,
  defaultSchema: string,
): readonly string[] {
  const deps = new Set<string>();

  if (owner !== undefined && owner !== selfIdentity) {
    deps.add(owner);
  }

  for (const match of bare.matchAll(REF_PATTERN)) {
    const { schema, name } = parseQualified(match[1], match[2]!, defaultSchema);
    const id = `table:${schema}.${name}`;

    if (id !== selfIdentity) {
      deps.add(id);
    }
  }

  for (const match of bare.matchAll(EXEC_FN_PATTERN)) {
    const { schema, name } = parseQualified(match[1], match[2]!, defaultSchema);
    const id = `function:${schema}.${name}()`;

    if (id !== selfIdentity) {
      deps.add(id);
    }
  }

  for (const match of bare.matchAll(
    /\b(?:from|join)\s+"?([a-zA-Z_][a-zA-Z0-9_$]*)"?\."?([a-zA-Z_][a-zA-Z0-9_$]*)"?/gi,
  )) {
    const schema = match[1]!.toLowerCase();
    const name = match[2]!.toLowerCase();
    const id = `table:${schema}.${name}`;

    if (id !== selfIdentity) {
      deps.add(id);
    }
  }

  for (const match of bare.matchAll(FROM_JOIN_PATTERN)) {
    const schema = UNQUOTE(match[1]!);
    const name = UNQUOTE(match[2]!);

    if (
      schema === "pg_catalog" ||
      schema === "information_schema" ||
      schema === "extensions" ||
      schema === "auth"
    ) {
      continue;
    }

    const id = `table:${schema}.${name}`;

    if (id !== selfIdentity) {
      deps.add(id);
    }
  }

  return [...deps].toSorted();
}

const CREATE_SCHEMA = new RegExp(
  String.raw`^create\s+schema\s+(?:if\s+not\s+exists\s+)?(${IDENT})`,
  "iu",
);

const CREATE_EXTENSION = new RegExp(
  String.raw`^create\s+extension\s+(?:if\s+not\s+exists\s+)?(${IDENT})`,
  "iu",
);

const CREATE_TABLE = new RegExp(
  String.raw`^create\s+(?:unlogged\s+|temp\s+|temporary\s+)?table\s+(?:if\s+not\s+exists\s+)?${QUALIFIED}`,
  "iu",
);

const ALTER_TABLE = new RegExp(
  String.raw`^alter\s+table\s+(?:if\s+exists\s+)?(?:only\s+)?${QUALIFIED}`,
  "iu",
);

const CREATE_VIEW = new RegExp(
  String.raw`^create\s+(?:or\s+replace\s+)?(?:materialized\s+)?view\s+(?:if\s+not\s+exists\s+)?${QUALIFIED}`,
  "iu",
);

const ALTER_VIEW = new RegExp(
  String.raw`^alter\s+(?:materialized\s+)?view\s+(?:if\s+exists\s+)?${QUALIFIED}`,
  "iu",
);

const CREATE_ROUTINE = new RegExp(
  String.raw`^create\s+(?:or\s+replace\s+)?(function|procedure)\s+${QUALIFIED}\s*\(`,
  "iu",
);

const DROP_ROUTINE = new RegExp(
  String.raw`^drop\s+(function|procedure)\s+(?:if\s+exists\s+)?${QUALIFIED}\s*\(`,
  "iu",
);

const CREATE_INDEX = new RegExp(
  String.raw`^create\s+(?:unique\s+)?index\s+(?:concurrently\s+)?(?:if\s+not\s+exists\s+)?(?:(${IDENT})\s+)?on\s+(?:only\s+)?${QUALIFIED}`,
  "iu",
);

const DROP_INDEX = new RegExp(
  String.raw`^drop\s+index\s+(?:concurrently\s+)?(?:if\s+exists\s+)?${QUALIFIED}`,
  "iu",
);

const CREATE_POLICY = new RegExp(
  String.raw`^create\s+policy\s+(${IDENT})\s+on\s+${QUALIFIED}`,
  "iu",
);

const DROP_POLICY = new RegExp(
  String.raw`^drop\s+policy\s+(?:if\s+exists\s+)?(${IDENT})\s+on\s+${QUALIFIED}`,
  "iu",
);

const CREATE_TRIGGER = new RegExp(
  String.raw`^create\s+(?:or\s+replace\s+)?(?:constraint\s+)?trigger\s+(${IDENT})[\s\S]*?\son\s+${QUALIFIED}(?=\s|;|$)`,
  "iu",
);

const DROP_TRIGGER = new RegExp(
  String.raw`^drop\s+trigger\s+(?:if\s+exists\s+)?(${IDENT})\s+on\s+${QUALIFIED}`,
  "iu",
);

const CREATE_EVENT_TRIGGER = new RegExp(
  String.raw`^create\s+event\s+trigger\s+(${IDENT})`,
  "iu",
);

const CREATE_TYPE = new RegExp(String.raw`^create\s+type\s+${QUALIFIED}`, "iu");

const CREATE_DOMAIN = new RegExp(
  String.raw`^create\s+domain\s+${QUALIFIED}`,
  "iu",
);

const CREATE_SEQUENCE = new RegExp(
  String.raw`^create\s+sequence\s+(?:if\s+not\s+exists\s+)?${QUALIFIED}`,
  "iu",
);

const GRANT_REVOKE_ROUTINE = new RegExp(
  String.raw`^(grant|revoke)\s+([\s\S]+?)\s+on\s+(function|procedure)\s+${QUALIFIED}\s*\(`,
  "iu",
);

const GRANT_REVOKE_SCHEMA = new RegExp(
  String.raw`^(grant|revoke)\s+([\s\S]+?)\s+on\s+schema\s+(${IDENT})\s+(?:to|from)\s+([^;]+)`,
  "iu",
);

const GRANT_REVOKE_TABLE = new RegExp(
  String.raw`^(grant|revoke)\s+([\s\S]+?)\s+on\s+(?:table\s+)?${QUALIFIED}\s+(?:to|from)\s+([^;]+)`,
  "iu",
);

const COMMENT_ON =
  /^comment\s+on\s+(table|view|function|procedure|column|policy|trigger)\s+([\s\S]+?)\s+is\s/iu;

/**
 * Extracts structured metadata (schema, identity, signature, owner, family,
 * dependencies) for every SQL statement in `sql`.
 */
export function extractSqlObjects(
  sql: string,
  defaultSchema = "public",
): readonly SqlStatementMeta[] {
  const rawStatements = splitSqlWithComments(sql);
  const views = new Set<string>();
  const results: SqlStatementMeta[] = [];

  for (const raw of rawStatements) {
    const bare = stripLeadingComments(raw);

    if (bare === "") {
      continue;
    }

    const viewMatch = CREATE_VIEW.exec(bare);

    if (viewMatch !== null) {
      const { schema, name } = parseQualified(
        viewMatch[1],
        viewMatch[2]!,
        defaultSchema,
      );

      views.add(`${schema}.${name}`);
    }
  }

  for (const raw of rawStatements) {
    const bare = stripLeadingComments(raw);

    if (bare === "") {
      continue;
    }

    const meta = classifyStatement(raw, bare, defaultSchema, views);
    results.push(meta);
  }

  return results;
}

function classifyStatement(
  raw: string,
  bare: string,
  defaultSchema: string,
  views: ReadonlySet<string>,
): SqlStatementMeta {
  const schemaMatch = CREATE_SCHEMA.exec(bare);

  if (schemaMatch !== null) {
    const schema = UNQUOTE(schemaMatch[1]!);
    const identity = `schema:${schema}`;

    return {
      schema,
      kind: "schema",
      identity,
      name: schema,
      dependencies: [],
      sql: raw,
    };
  }

  const extMatch = CREATE_EXTENSION.exec(bare);

  if (extMatch !== null) {
    const name = UNQUOTE(extMatch[1]!);
    const identity = `extension:${name}`;

    return {
      schema: defaultSchema,
      kind: "extension",
      identity,
      name,
      dependencies: [],
      sql: raw,
    };
  }

  const tableMatch = CREATE_TABLE.exec(bare);

  if (tableMatch !== null) {
    const { schema, name } = parseQualified(
      tableMatch[1],
      tableMatch[2]!,
      defaultSchema,
    );

    const identity = `table:${schema}.${name}`;

    return {
      schema,
      kind: "table",
      identity,
      name,
      dependencies: extractDependencies(
        bare,
        identity,
        undefined,
        defaultSchema,
      ),
      sql: raw,
    };
  }

  const alterTableMatch = ALTER_TABLE.exec(bare);

  if (alterTableMatch !== null) {
    const { schema, name } = parseQualified(
      alterTableMatch[1],
      alterTableMatch[2]!,
      defaultSchema,
    );

    const owner = `table:${schema}.${name}`;
    const addConstraint = /\badd\s+constraint\s+("?(?:[^"\s]+)"?)/iu.exec(bare);

    const addColumn =
      /\badd\s+column\s+(?:if\s+not\s+exists\s+)?("?(?:[^"\s]+)"?)/iu.exec(
        bare,
      );

    const isRls = /\benable\s+row\s+level\s+security\b/iu.test(bare);

    const suffix = addConstraint
      ? `constraint:${UNQUOTE(addConstraint[1]!)}`
      : addColumn
        ? `column:${UNQUOTE(addColumn[1]!)}`
        : isRls
          ? "rls"
          : bare.slice(0, 60).replaceAll(/\s+/g, " ").toLowerCase();

    const kind: SqlObjectKind = addConstraint ? "constraint" : "table";
    const identity = `${kind}:${schema}.${name}:${suffix}`;

    return {
      schema,
      kind,
      identity,
      name,
      owner,
      dependencies: extractDependencies(bare, identity, owner, defaultSchema),
      sql: raw,
    };
  }

  const viewMatch = CREATE_VIEW.exec(bare);

  if (viewMatch !== null) {
    const { schema, name } = parseQualified(
      viewMatch[1],
      viewMatch[2]!,
      defaultSchema,
    );

    const identity = `view:${schema}.${name}`;

    return {
      schema,
      kind: "view",
      identity,
      name,
      dependencies: extractDependencies(
        bare,
        identity,
        undefined,
        defaultSchema,
      ),
      sql: raw,
    };
  }

  const alterViewMatch = ALTER_VIEW.exec(bare);

  if (alterViewMatch !== null) {
    const { schema, name } = parseQualified(
      alterViewMatch[1],
      alterViewMatch[2]!,
      defaultSchema,
    );

    const owner = `view:${schema}.${name}`;
    const identity = `view:${schema}.${name}:alter`;

    return {
      schema,
      kind: "view",
      identity,
      name,
      owner,
      dependencies: extractDependencies(bare, identity, owner, defaultSchema),
      sql: raw,
    };
  }

  const routineMatch = CREATE_ROUTINE.exec(bare);

  if (routineMatch !== null) {
    const kind =
      routineMatch[1]!.toLowerCase() === "procedure" ? "procedure" : "function";

    const { schema, name } = parseQualified(
      routineMatch[2],
      routineMatch[3]!,
      defaultSchema,
    );

    const openIdx = bare.indexOf("(", routineMatch.index);
    const args = normalizeArgTypes(extractParenList(bare, openIdx));
    const signature = `${schema}.${name}(${args})`;
    const identity = `${kind}:${signature}`;

    return {
      schema,
      kind,
      identity,
      name,
      signature,
      family: routineFamilyOf(name),
      dependencies: extractDependencies(
        bare,
        identity,
        undefined,
        defaultSchema,
      ),
      sql: raw,
    };
  }

  const dropRoutineMatch = DROP_ROUTINE.exec(bare);

  if (dropRoutineMatch !== null) {
    const kind =
      dropRoutineMatch[1]!.toLowerCase() === "procedure"
        ? "procedure"
        : "function";

    const { schema, name } = parseQualified(
      dropRoutineMatch[2],
      dropRoutineMatch[3]!,
      defaultSchema,
    );

    const openIdx = bare.indexOf("(", dropRoutineMatch.index);
    const args = normalizeArgTypes(extractParenList(bare, openIdx));
    const signature = `${schema}.${name}(${args})`;
    const owner = `${kind}:${signature}`;
    const identity = `drop:${kind}:${signature}`;

    return {
      schema,
      kind,
      identity,
      name,
      signature,
      owner,
      family: routineFamilyOf(name),
      dependencies: [],
      sql: raw,
    };
  }

  const indexMatch = CREATE_INDEX.exec(bare);

  if (indexMatch !== null) {
    const indexName =
      indexMatch[1] === undefined ? "unnamed" : UNQUOTE(indexMatch[1]);

    const { schema, name: tableName } = parseQualified(
      indexMatch[2],
      indexMatch[3]!,
      defaultSchema,
    );

    const owner = `table:${schema}.${tableName}`;
    const identity = `index:${schema}.${indexName}`;

    return {
      schema,
      kind: "index",
      identity,
      name: indexName,
      signature: `${schema}.${tableName}.${indexName}`,
      owner,
      dependencies: [owner],
      sql: raw,
    };
  }

  const dropIndexMatch = DROP_INDEX.exec(bare);

  if (dropIndexMatch !== null) {
    const { schema, name } = parseQualified(
      dropIndexMatch[1],
      dropIndexMatch[2]!,
      defaultSchema,
    );

    const identity = `drop:index:${schema}.${name}`;

    return {
      schema,
      kind: "index",
      identity,
      name,
      dependencies: [],
      sql: raw,
    };
  }

  const policyMatch = CREATE_POLICY.exec(bare);

  if (policyMatch !== null) {
    const policyName = UNQUOTE(policyMatch[1]!);

    const { schema, name: tableName } = parseQualified(
      policyMatch[2],
      policyMatch[3]!,
      defaultSchema,
    );

    const owner = `table:${schema}.${tableName}`;
    const identity = `policy:${schema}.${tableName}:${policyName}`;

    return {
      schema,
      kind: "policy",
      identity,
      name: policyName,
      signature: `${schema}.${tableName}:${policyName}`,
      owner,
      dependencies: extractDependencies(bare, identity, owner, defaultSchema),
      sql: raw,
    };
  }

  const dropPolicyMatch = DROP_POLICY.exec(bare);

  if (dropPolicyMatch !== null) {
    const policyName = UNQUOTE(dropPolicyMatch[1]!);

    const { schema, name: tableName } = parseQualified(
      dropPolicyMatch[2],
      dropPolicyMatch[3]!,
      defaultSchema,
    );

    const owner = `table:${schema}.${tableName}`;
    const identity = `drop:policy:${schema}.${tableName}:${policyName}`;

    return {
      schema,
      kind: "policy",
      identity,
      name: policyName,
      owner,
      dependencies: [owner],
      sql: raw,
    };
  }

  const triggerMatch = CREATE_TRIGGER.exec(bare);

  if (triggerMatch !== null) {
    const triggerName = UNQUOTE(triggerMatch[1]!);

    const { schema, name: tableName } = parseQualified(
      triggerMatch[2],
      triggerMatch[3]!,
      defaultSchema,
    );

    const owner = `table:${schema}.${tableName}`;
    const identity = `trigger:${schema}.${tableName}:${triggerName}`;

    return {
      schema,
      kind: "trigger",
      identity,
      name: triggerName,
      signature: `${schema}.${tableName}:${triggerName}`,
      owner,
      dependencies: extractDependencies(bare, identity, owner, defaultSchema),
      sql: raw,
    };
  }

  const dropTriggerMatch = DROP_TRIGGER.exec(bare);

  if (dropTriggerMatch !== null) {
    const triggerName = UNQUOTE(dropTriggerMatch[1]!);

    const { schema, name: tableName } = parseQualified(
      dropTriggerMatch[2],
      dropTriggerMatch[3]!,
      defaultSchema,
    );

    const owner = `table:${schema}.${tableName}`;
    const identity = `drop:trigger:${schema}.${tableName}:${triggerName}`;

    return {
      schema,
      kind: "trigger",
      identity,
      name: triggerName,
      owner,
      dependencies: [owner],
      sql: raw,
    };
  }

  const eventTriggerMatch = CREATE_EVENT_TRIGGER.exec(bare);

  if (eventTriggerMatch !== null) {
    const name = UNQUOTE(eventTriggerMatch[1]!);
    const identity = `event_trigger:${name}`;

    return {
      schema: defaultSchema,
      kind: "event_trigger",
      identity,
      name,
      dependencies: extractDependencies(
        bare,
        identity,
        undefined,
        defaultSchema,
      ),
      sql: raw,
    };
  }

  const grantRoutineMatch = GRANT_REVOKE_ROUTINE.exec(bare);

  if (grantRoutineMatch !== null) {
    const kind =
      grantRoutineMatch[1]!.toLowerCase() === "revoke" ? "revoke" : "grant";

    const privilege = grantRoutineMatch[2]!
      .trim()
      .toLowerCase()
      .replaceAll(/\s+/g, " ");

    const routineKind =
      grantRoutineMatch[3]!.toLowerCase() === "procedure"
        ? "procedure"
        : "function";

    const { schema, name } = parseQualified(
      grantRoutineMatch[4],
      grantRoutineMatch[5]!,
      defaultSchema,
    );

    const openIdx = bare.indexOf("(", grantRoutineMatch.index);
    const args = normalizeArgTypes(extractParenList(bare, openIdx));
    const afterParen = bare.slice(bare.indexOf(")", openIdx) + 1);
    const roleMatch = /\b(?:to|from)\s+([^;]+)/iu.exec(afterParen);

    const roles = (roleMatch?.[1] ?? "")
      .split(",")
      .map((r) => r.trim().toLowerCase())
      .filter((r) => r.length > 0)
      .toSorted()
      .join(",");

    const signature = `${schema}.${name}(${args})`;
    const owner = `${routineKind}:${signature}`;
    const identity = `${kind}:${routineKind}:${signature}:${privilege}:${roles}`;

    return {
      schema,
      kind,
      identity,
      name,
      signature,
      owner,
      family: routineFamilyOf(name),
      dependencies: [owner],
      sql: raw,
    };
  }

  const grantSchemaMatch = GRANT_REVOKE_SCHEMA.exec(bare);

  if (grantSchemaMatch !== null) {
    const kind =
      grantSchemaMatch[1]!.toLowerCase() === "revoke" ? "revoke" : "grant";

    const privilege = grantSchemaMatch[2]!
      .trim()
      .toLowerCase()
      .replaceAll(/\s+/g, " ");

    const schema = UNQUOTE(grantSchemaMatch[3]!);

    const roles = grantSchemaMatch[4]!
      .split(",")
      .map((r) => r.trim().toLowerCase())
      .filter((r) => r.length > 0)
      .toSorted()
      .join(",");

    const owner = `schema:${schema}`;
    const identity = `${kind}:schema:${schema}:${privilege}:${roles}`;

    return {
      schema,
      kind,
      identity,
      name: schema,
      owner,
      dependencies: [owner],
      sql: raw,
    };
  }

  const grantTableMatch = GRANT_REVOKE_TABLE.exec(bare);

  if (grantTableMatch !== null) {
    const kind =
      grantTableMatch[1]!.toLowerCase() === "revoke" ? "revoke" : "grant";

    const privilege = grantTableMatch[2]!
      .trim()
      .toLowerCase()
      .replaceAll(/\s+/g, " ");

    const { schema, name } = parseQualified(
      grantTableMatch[3],
      grantTableMatch[4]!,
      defaultSchema,
    );

    const roles = grantTableMatch[5]!
      .split(",")
      .map((r) => r.trim().toLowerCase())
      .filter((r) => r.length > 0)
      .toSorted()
      .join(",");

    const targetKind = views.has(`${schema}.${name}`) ? "view" : "table";
    const owner = `${targetKind}:${schema}.${name}`;
    const identity = `${kind}:${targetKind}:${schema}.${name}:${privilege}:${roles}`;

    return {
      schema,
      kind,
      identity,
      name,
      owner,
      dependencies: [owner],
      sql: raw,
    };
  }

  const typeMatch = CREATE_TYPE.exec(bare);

  if (typeMatch !== null) {
    const { schema, name } = parseQualified(
      typeMatch[1],
      typeMatch[2]!,
      defaultSchema,
    );

    const identity = `type:${schema}.${name}`;

    return { schema, kind: "type", identity, name, dependencies: [], sql: raw };
  }

  const domainMatch = CREATE_DOMAIN.exec(bare);

  if (domainMatch !== null) {
    const { schema, name } = parseQualified(
      domainMatch[1],
      domainMatch[2]!,
      defaultSchema,
    );

    const identity = `domain:${schema}.${name}`;

    return {
      schema,
      kind: "domain",
      identity,
      name,
      dependencies: [],
      sql: raw,
    };
  }

  const seqMatch = CREATE_SEQUENCE.exec(bare);

  if (seqMatch !== null) {
    const { schema, name } = parseQualified(
      seqMatch[1],
      seqMatch[2]!,
      defaultSchema,
    );

    const identity = `sequence:${schema}.${name}`;

    return {
      schema,
      kind: "sequence",
      identity,
      name,
      dependencies: [],
      sql: raw,
    };
  }

  const commentMatch = COMMENT_ON.exec(bare);

  if (commentMatch !== null) {
    const targetKind = commentMatch[1]!.toLowerCase();
    const targetExpr = commentMatch[2]!.trim();
    const qualified = new RegExp(`^${QUALIFIED}`, "iu").exec(targetExpr);

    if (qualified !== null) {
      const { schema, name } = parseQualified(
        qualified[1],
        qualified[2]!,
        defaultSchema,
      );

      const ownerKind =
        targetKind === "view"
          ? "view"
          : targetKind === "function" || targetKind === "procedure"
            ? targetKind
            : "table";

      const owner =
        ownerKind === "function" || ownerKind === "procedure"
          ? `${ownerKind}:${schema}.${name}(${normalizeArgTypes(extractParenList(targetExpr, targetExpr.indexOf("(")))})`
          : `${ownerKind}:${schema}.${name}`;

      const identity = `comment:${targetKind}:${schema}.${name}`;

      return {
        schema,
        kind: "comment",
        identity,
        name,
        owner,
        ...(ownerKind === "function" || ownerKind === "procedure"
          ? { family: routineFamilyOf(name) }
          : {}),
        dependencies: [owner],
        sql: raw,
      };
    }
  }

  const fallbackName = bare.slice(0, 48).replaceAll(/\s+/g, " ").toLowerCase();

  return {
    schema: defaultSchema,
    kind: "other",
    identity: `other:${defaultSchema}:${fallbackName}`,
    name: fallbackName,
    dependencies: [],
    sql: raw,
  };
}
