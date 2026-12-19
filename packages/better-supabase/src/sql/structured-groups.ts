import type { SqlStatementMeta } from "./structured.ts";

export interface StructuredSqlGroup {
  readonly targetKind: "table" | "view" | "routine" | "schema";
  readonly schema: string;
  readonly name: string;
  readonly statements: readonly SqlStatementMeta[];
}

const ROUTINE_VERBS = new Set([
  "create",
  "update",
  "upsert",
  "save",
  "delete",
  "remove",
  "drop",
  "get",
  "list",
  "page",
  "find",
  "search",
  "count",
  "set",
  "reset",
  "clear",
  "add",
  "assign",
  "unassign",
  "accept",
  "decline",
  "approve",
  "reject",
  "cancel",
  "close",
  "reopen",
  "archive",
  "restore",
  "clone",
  "move",
  "resolve",
  "record",
  "emit",
  "sync",
  "roll",
  "snooze",
  "mark",
  "check",
  "can",
  "has",
  "is",
  "remember",
  "resend",
  "revoke",
  "invite",
  "post",
  "void",
  "lock",
  "unlock",
  "claim",
  "release",
]);

/** Derives a stable routine family name from a function or procedure name. */
export function routineFamilyOf(name: string): string {
  const clean = name.replace(/^bsb_/, "").toLowerCase();
  const segments = clean.split("_").filter((part) => part.length > 0);

  if (segments.length <= 1) {
    return clean || "routines";
  }

  if (ROUTINE_VERBS.has(segments[0]!)) {
    return segments.slice(1).join("_");
  }

  return segments[0]!;
}

/**
 * Groups extracted SQL statements by owner so grants, policies, indexes,
 * triggers, and comments stay co-located with their owning table, view, or
 * routine family in structured declarative layouts.
 */
export function groupStatementsByOwner(
  statements: readonly SqlStatementMeta[],
): readonly StructuredSqlGroup[] {
  const buckets = new Map<
    string,
    {
      readonly targetKind: "table" | "view" | "routine" | "schema";
      readonly schema: string;
      readonly name: string;
      readonly statements: SqlStatementMeta[];
    }
  >();

  const ownedViews = new Set<string>();

  for (const stmt of statements) {
    if (stmt.kind === "view" && stmt.owner === undefined) {
      ownedViews.add(`${stmt.schema}.${stmt.name}`);
    }
  }

  const push = (
    targetKind: "table" | "view" | "routine" | "schema",
    schema: string,
    name: string,
    stmt: SqlStatementMeta,
  ): void => {
    const key = `${targetKind}:${schema}:${name}`;
    const existing = buckets.get(key);

    if (existing === undefined) {
      buckets.set(key, { targetKind, schema, name, statements: [stmt] });
    } else {
      existing.statements.push(stmt);
    }
  };

  for (const stmt of statements) {
    const owner = stmt.owner;

    if (stmt.kind === "table" && owner === undefined) {
      push("table", stmt.schema, stmt.name, stmt);
      continue;
    }

    if (stmt.kind === "view" && owner === undefined) {
      push("view", stmt.schema, stmt.name, stmt);
      continue;
    }

    if (owner !== undefined) {
      if (owner.startsWith("table:")) {
        const ref = owner.slice("table:".length);
        const dot = ref.indexOf(".");
        const schema = dot === -1 ? stmt.schema : ref.slice(0, dot);
        const name = dot === -1 ? ref : ref.slice(dot + 1);
        push(ownedViews.has(ref) ? "view" : "table", schema, name, stmt);
        continue;
      }

      if (owner.startsWith("view:")) {
        const ref = owner.slice("view:".length);
        const dot = ref.indexOf(".");
        const schema = dot === -1 ? stmt.schema : ref.slice(0, dot);
        const name = dot === -1 ? ref : ref.slice(dot + 1);
        push("view", schema, name, stmt);
        continue;
      }

      if (owner.startsWith("function:") || owner.startsWith("procedure:")) {
        const family = stmt.family ?? routineFamilyOf(stmt.name);
        push("routine", stmt.schema, family, stmt);
        continue;
      }
    }

    if (stmt.kind === "function" || stmt.kind === "procedure") {
      const family = stmt.family ?? routineFamilyOf(stmt.name);
      push("routine", stmt.schema, family, stmt);
      continue;
    }

    push("schema", stmt.schema, "schema", stmt);
  }

  return [...buckets.values()];
}
