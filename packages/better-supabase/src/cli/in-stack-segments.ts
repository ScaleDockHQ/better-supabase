import type { Diagnostic } from "@supabase/pg-delta";
import type { RenderedPlanFile } from "@supabase/pg-delta/frontends";

import { byCodePoint } from "./compare.ts";

/** A DML statement found in declarative schema files outside migrations. */
export interface SchemaDmlFinding {
  readonly file: string;
  readonly stmt: string;
}

/** A warning or skipped statement with its source location when available. */
export interface DiffWarning {
  readonly code: string;
  readonly severity: "warning" | "error";
  readonly message: string;
  readonly file?: string;
  readonly line?: number;
  readonly routineState?: "invalid" | "unvalidated";
}

const LEADING_SQL_COMMENTS = /^(?:\s|--[^\n]*\n|\/\*[\s\S]*?\*\/)*/u;
const SCHEMA_DML_HEAD = /^(?:insert|update|delete|merge|truncate)\b/iu;
const BLOCK_DATA_FILE = /(?:^|\/)(?:data\.sql|[^/]+[_.-]data\.sql)$/u;

/**
 * Flags DML statements skipped by pg-delta or reported via `data_statement`
 * diagnostics in declarative schema files (including `_custom/`). Seed/data
 * statements belong in migrations or block data files so declarative schemas
 * stay pure DDL.
 */
export function findSchemaDml(
  skipped: readonly { readonly file: string; readonly stmt: string }[],
  diagnostics: readonly Diagnostic[] = [],
): readonly SchemaDmlFinding[] {
  const fromSkipped = skipped.flatMap((entry) => {
    if (BLOCK_DATA_FILE.test(entry.file)) {
      return [];
    }

    const head = entry.stmt.replace(LEADING_SQL_COMMENTS, "");

    return SCHEMA_DML_HEAD.test(head)
      ? [{ file: entry.file, stmt: entry.stmt.trim() }]
      : [];
  });

  const fromDiagnostics = diagnostics.flatMap((diagnostic) => {
    if (diagnostic.code !== "data_statement") {
      return [];
    }

    const file =
      typeof diagnostic.context?.["file"] === "string"
        ? diagnostic.context["file"]
        : "declarative schema";

    if (BLOCK_DATA_FILE.test(file)) {
      return [];
    }

    return [{ file, stmt: diagnostic.message }];
  });

  return [...fromSkipped, ...fromDiagnostics];
}

/** Counts top-level executable SQL statements in a rendered file body. */
function countExecutableStatements(sql: string): number {
  let count = 0;
  let hasToken = false;
  let inSingle = false;
  let inDouble = false;
  let dollarTag: string | null = null;

  for (let index = 0; index < sql.length; index += 1) {
    const char = sql[index] ?? "";
    const next = sql[index + 1] ?? "";

    if (dollarTag !== null) {
      if (sql.startsWith(dollarTag, index)) {
        index += dollarTag.length - 1;
        dollarTag = null;
      }

      continue;
    }

    if (inSingle) {
      if (char === "'" && next === "'") {
        index += 1;
      } else if (char === "'") {
        inSingle = false;
      }

      continue;
    }

    if (inDouble) {
      if (char === '"' && next === '"') {
        index += 1;
      } else if (char === '"') {
        inDouble = false;
      }

      continue;
    }

    if (char === "-" && next === "-") {
      while (index < sql.length && sql[index] !== "\n") {
        index += 1;
      }

      continue;
    }

    if (char === "/" && next === "*") {
      index += 2;

      while (
        index < sql.length &&
        !(sql[index] === "*" && sql[index + 1] === "/")
      ) {
        index += 1;
      }

      index += 1;
      continue;
    }

    if (char === "'") {
      inSingle = true;
      hasToken = true;
      continue;
    }

    if (char === '"') {
      inDouble = true;
      hasToken = true;
      continue;
    }

    if (char === "$") {
      const match = /^\$[A-Za-z_0-9]*\$/u.exec(sql.slice(index));

      if (match !== null) {
        dollarTag = match[0];
        index += dollarTag.length - 1;
        hasToken = true;
        continue;
      }
    }

    if (char === ";") {
      if (hasToken) {
        count += 1;
        hasToken = false;
      }

      continue;
    }

    if (!/\s/u.test(char)) {
      hasToken = true;
    }
  }

  if (hasToken) {
    count += 1;
  }

  return count;
}

/**
 * Checks rendered segments against what the Supabase migration runner can
 * execute safely. Non-transactional segments with multiple statements fail when
 * a runner submits the file in a single multi-statement query (which Postgres
 * wraps in an implicit transaction block).
 */
export function validateRunnerSegments(
  files: readonly RenderedPlanFile[],
): readonly string[] {
  const problems: string[] = [];

  for (const file of files) {
    const label = file.suffix === null ? "migration" : `segment ${file.suffix}`;
    const statements = countExecutableStatements(file.contents);

    if (statements === 0) {
      problems.push(`${label} is empty and cannot be written.`);
    } else if (!file.transactional && statements > 1) {
      problems.push(
        `${label} is non-transactional but contains ${String(statements)} statements; the Supabase migration runner executes multi-statement files inside an implicit transaction block.`,
      );
    }
  }

  return problems;
}

/** Extracts non-blocking warnings and routine body status with source locations. */
export function extractDiffWarnings(
  diagnostics: readonly Diagnostic[],
): readonly DiffWarning[] {
  return diagnostics
    .flatMap((diagnostic): DiffWarning[] => {
      const ctx = diagnostic.context ?? {};
      const file = typeof ctx["file"] === "string" ? ctx["file"] : undefined;
      const line = typeof ctx["line"] === "number" ? ctx["line"] : undefined;

      const routineState: DiffWarning["routineState"] =
        diagnostic.code === "invalid_routine_body"
          ? "invalid"
          : diagnostic.code === "routine_body_not_validated"
            ? "unvalidated"
            : /routine|function|procedure|body/iu.test(diagnostic.code) ||
                /function body|check_function_bodies|routine body/iu.test(
                  diagnostic.message,
                )
              ? diagnostic.severity === "error"
                ? "invalid"
                : "unvalidated"
              : undefined;

      if (diagnostic.severity !== "warning" && routineState === undefined) {
        return [];
      }

      return [
        {
          code: diagnostic.code,
          severity: diagnostic.severity === "error" ? "error" : "warning",
          message: diagnostic.message,
          ...(file === undefined ? {} : { file }),
          ...(line === undefined ? {} : { line }),
          ...(routineState === undefined ? {} : { routineState }),
        },
      ];
    })
    .toSorted((left, right) => {
      const byCode = byCodePoint(left.code, right.code);

      if (byCode !== 0) {
        return byCode;
      }

      const bySeverity = byCodePoint(left.severity, right.severity);

      if (bySeverity !== 0) {
        return bySeverity;
      }

      const byFile = byCodePoint(left.file ?? "", right.file ?? "");

      if (byFile !== 0) {
        return byFile;
      }

      const byLine = (left.line ?? -1) - (right.line ?? -1);

      if (byLine !== 0) {
        return byLine;
      }

      return byCodePoint(left.message, right.message);
    });
}
