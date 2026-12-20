import { sqlIdent } from "../core/template.ts";
import { createFunction } from "./emit/function.ts";
import { userGrant } from "./shared.ts";

/** Access policy emitted right after a SQL function definition. */
export type SqlFunctionAccess =
  | { readonly kind: "user"; readonly signature: string }
  | { readonly kind: "internal"; readonly signature: string };

/** Options for emitting a schema-safe SQL function with explicit grants/revokes. */
export interface SqlFunctionOptions {
  readonly comment?: string;
  readonly drops?: readonly string[];
  readonly name: string;
  readonly args: string;
  readonly returns: string;
  readonly language: "sql" | "plpgsql";
  readonly volatility?: "immutable" | "stable" | "volatile";
  readonly security?: "definer" | "invoker";
  readonly body: string;
  readonly access: SqlFunctionAccess;
}

/**
 * Emits a `create or replace function` block with `set search_path = ''` and
 * explicit `revoke`/`grant` statements so every function declares its security
 * posture and caller access in one place.
 */
export function sqlFunction(options: SqlFunctionOptions): string {
  const parts: string[] = [];

  if (options.comment !== undefined && options.comment !== "") {
    parts.push(options.comment);
  }

  for (const drop of options.drops ?? []) {
    if (drop !== "") {
      parts.push(drop);
    }
  }

  parts.push(
    createFunction({
      name: options.name,
      args: options.args,
      returns: options.returns,
      language: options.language,
      body: options.body,
      ...(options.volatility === undefined
        ? {}
        : { volatility: options.volatility }),
      ...(options.security === undefined ? {} : { security: options.security }),
    }),
    options.access.kind === "user"
      ? userGrant(options.access.signature)
      : `revoke execute on function ${options.access.signature} from public, anon, authenticated;`,
  );

  return parts.join("\n");
}

/** Options for emitting a foreign-key or lookup index with `if not exists`. */
export interface FkIndexOptions {
  readonly name: string;
  readonly table: string;
  readonly columns: readonly string[];
  readonly where?: string;
}

/**
 * Emits `create index if not exists <ident> on <table> (<columns>) [where
 * ...]`.
 */
export function fkIndexSql(options: FkIndexOptions): string {
  const where = options.where === undefined ? "" : ` where ${options.where}`;

  return `create index if not exists ${sqlIdent(options.name)} on ${options.table} (${options.columns.join(", ")})${where};`;
}

/**
 * Options for emitting a managed table with alters, indexes, RLS lock and
 * policies.
 */
export interface ManagedTableOptions {
  readonly table: string;
  readonly body: string;
  readonly postTableSuffix?: string;
  readonly preIndexLines?: readonly string[];
  readonly indexes?: readonly string[];
  readonly lock: string;
  readonly policies?: readonly string[];
}

/**
 * Emits `create table if not exists` followed by optional alter statements,
 * indexes, RLS enablement + privilege lock, and policies.
 */
export function managedTableSql(options: ManagedTableOptions): string {
  const header = `create table if not exists ${options.table} (\n${options.body}\n);${options.postTableSuffix ?? ""}`;
  const preIndex = (options.preIndexLines ?? []).join("");
  const indexLines = options.indexes ?? [];
  const prefix = `${preIndex}${indexLines.join("\n")}`;

  return [
    header,
    ...(prefix === "" ? [] : [prefix]),
    options.lock,
    ...(options.policies ?? []),
  ].join("\n");
}
