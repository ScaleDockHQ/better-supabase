import type { SqlFormatOptions } from "@supabase/pg-delta/sql-format";
import type { SupportedVersion } from "@supabase/pg-parser";

import { formatSqlStatements } from "@supabase/pg-delta/sql-format";
import { PgParser } from "@supabase/pg-parser";
import { createHash } from "node:crypto";

import type { BlockSqlFile } from "../../sql/index.ts";

import { extractSqlObjects, splitSqlWithComments } from "../../sql/index.ts";
import { grammarFor } from "../schema-reader/index.ts";

const BSB_HASH_LINE = /^-- @bsb-hash sha256:([0-9a-f]{64})$/m;

const BSB_MARKER_LINE =
  /^(-- @bsb-(?:block|block-data|block-test|tables)[^\n]*)\n/m;

function withBlockHash(contents: string): string {
  if (BSB_HASH_LINE.test(contents)) {
    return contents;
  }

  const split = contents.indexOf("\n\n");
  const body = split === -1 ? "" : contents.slice(split + 2);
  const hash = createHash("sha256").update(body).digest("hex");
  const line = `-- @bsb-hash sha256:${hash}`;

  return BSB_MARKER_LINE.test(contents)
    ? contents.replace(BSB_MARKER_LINE, `$1\n${line}\n`)
    : `${line}\n${contents}`;
}

/** Thrown when SQL formatting alters parsed statements or opaque bodies. */
export class SqlFormatVerificationError extends Error {
  readonly reason: string;

  constructor(reason: string) {
    super(`SQL formatting verification failed: ${reason}`);
    this.name = "SqlFormatVerificationError";
    this.reason = reason;
  }
}

export interface FormatRenderedSqlOptions extends SqlFormatOptions {
  /** Postgres grammar major version for AST verification. Defaults to 17. */
  readonly postgresMajor?: number;
  /**
   * Optional custom formatter override (defaults to
   * `@supabase/pg-delta/sql-format`'s `formatSqlStatements`).
   */
  readonly formatter?: (
    statements: string[],
    options?: SqlFormatOptions,
  ) => string[];
}

const parsers = new Map<SupportedVersion, PgParser<SupportedVersion>>();

/**
 * Process-local cache of verified default-formatted SQL, keyed by grammar major
 * and SHA-256 of the input SQL. Default formatting is pure and deterministic,
 * so reusing verified results avoids redundant WASM parses when unchanged block
 * files are re-rendered in the same process.
 */
const formattedCache = new Map<string, string>();

function parserFor(major: number | undefined): PgParser<SupportedVersion> {
  const version = grammarFor(major);

  const existing = parsers.get(version);

  if (existing !== undefined) {
    return existing;
  }

  const created = new PgParser({ version });
  parsers.set(version, created);

  return created;
}

/** A parse tree as JSON without source positions, for structural equivalence. */
function normalizedTreeKey(tree: unknown): string {
  return JSON.stringify(tree, (key, value: unknown) =>
    key === "location" || key === "stmt_location" || key === "stmt_len"
      ? undefined
      : value,
  );
}

/**
 * Extracts all dollar-quoted opaque bodies (`$$...$$`, `$tag$...$tag$`) from
 * `sql` in source order so formatting can be checked against body alteration.
 */
export function extractOpaqueBodies(sql: string): readonly string[] {
  const bodies: string[] = [];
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

        if (close !== -1) {
          bodies.push(sql.slice(i, close + tag.length));
          i = close + tag.length;
          continue;
        }
      }
    }

    i += 1;
  }

  return bodies;
}

/** Whether a chunk consists solely of comments and whitespace. */
function isCommentOnly(text: string): boolean {
  let i = 0;
  const len = text.length;

  while (i < len) {
    const ch = text[i]!;

    if (/\s/.test(ch)) {
      i += 1;
      continue;
    }

    if (ch === "-" && text[i + 1] === "-") {
      const nl = text.indexOf("\n", i + 2);
      i = nl === -1 ? len : nl + 1;
      continue;
    }

    if (ch === "/" && text[i + 1] === "*") {
      const close = text.indexOf("*/", i + 2);
      i = close === -1 ? len : close + 2;
      continue;
    }

    return false;
  }

  return true;
}

/**
 * Restores a missing `;` terminator on a formatted SQL statement while keeping
 * any trailing line comments after the terminator.
 */
export function restoreTerminator(statement: string): string {
  const trimmed = statement.trimEnd();

  if (trimmed === "" || isCommentOnly(trimmed)) {
    return trimmed;
  }

  const lines = trimmed.split("\n");
  let lastCodeLine = lines.length - 1;

  while (lastCodeLine >= 0) {
    const line = lines[lastCodeLine]!.trim();

    if (line === "" || line.startsWith("--")) {
      lastCodeLine -= 1;
      continue;
    }

    break;
  }

  if (lastCodeLine < 0) {
    return trimmed;
  }

  const target = lines[lastCodeLine]!;
  // Check if the code portion (before any inline -- comment) already ends with ;
  const inlineComment = target.indexOf("--");

  const codePart =
    inlineComment === -1
      ? target.trimEnd()
      : target.slice(0, inlineComment).trimEnd();

  const commentPart =
    inlineComment === -1 ? "" : ` ${target.slice(inlineComment).trimStart()}`;

  if (codePart.endsWith(";")) {
    return trimmed;
  }

  lines[lastCodeLine] = `${codePart};${commentPart}`;

  return lines.join("\n");
}

const HASH_LINE = /^-- @bsb-hash sha256:[0-9a-f]{64}\n?/m;

function splitHeaderAndBody(sql: string): {
  readonly header: string;
  readonly body: string;
} {
  if (!sql.startsWith("-- ")) {
    return { header: "", body: sql };
  }

  const split = sql.indexOf("\n\n");

  if (split === -1) {
    return { header: "", body: sql };
  }

  const header = sql.slice(0, split).replace(HASH_LINE, "").trimEnd();
  const body = sql.slice(split + 2);

  return { header, body };
}

/**
 * Formats rendered SQL through pinned `@supabase/pg-delta/sql-format`
 * (`formatSqlStatements`), restores terminators, preserves comments and opaque
 * bodies, rejects formatting that alters parsed statements, and recomputes the
 * `-- @bsb-hash` line over the final bytes.
 */
export async function formatRenderedSql(
  sql: string,
  options: FormatRenderedSqlOptions = {},
): Promise<string> {
  const {
    postgresMajor,
    formatter = formatSqlStatements,
    ...formatOpts
  } = options;

  const canCache =
    options.formatter === undefined && Object.keys(formatOpts).length === 0;

  const cacheKey = canCache
    ? `${String(grammarFor(postgresMajor))}:${createHash("sha256").update(sql).digest("hex")}`
    : undefined;

  if (cacheKey !== undefined) {
    const hit = formattedCache.get(cacheKey);

    if (hit !== undefined) {
      return hit;
    }
  }

  const parser = parserFor(postgresMajor);
  const { header, body } = splitHeaderAndBody(sql);

  const resolvedOpts: SqlFormatOptions = {
    keywordCase: "preserve",
    preserveRoutineBodies: true,
    preserveViewBodies: true,
    preserveRuleBodies: true,
    ...formatOpts,
  };

  const statements = splitSqlWithComments(body);
  const formattedParts: string[] = [];

  for (const statement of statements) {
    if (isCommentOnly(statement)) {
      formattedParts.push(statement);
      continue;
    }

    const formatted = formatter([statement], resolvedOpts);

    for (const piece of formatted) {
      const terminated = restoreTerminator(piece);

      if (terminated.length > 0) {
        formattedParts.push(terminated);
      }
    }
  }

  const formattedBody =
    formattedParts.length === 0 ? "" : `${formattedParts.join("\n\n")}\n`;

  const beforeBodies = extractOpaqueBodies(body);
  const afterBodies = extractOpaqueBodies(formattedBody);

  if (
    beforeBodies.length !== afterBodies.length ||
    beforeBodies.some((item, idx) => item !== afterBodies[idx])
  ) {
    throw new SqlFormatVerificationError(
      "formatting altered a dollar-quoted opaque body",
    );
  }

  const [beforeParsed, afterParsed] = await Promise.all([
    parser.parse(body),
    parser.parse(formattedBody),
  ]);

  if (beforeParsed.error !== undefined) {
    throw new SqlFormatVerificationError(
      `original SQL did not parse: ${beforeParsed.error.message}`,
    );
  }

  if (afterParsed.error !== undefined) {
    throw new SqlFormatVerificationError(
      `formatted SQL did not parse: ${afterParsed.error.message}`,
    );
  }

  if (
    normalizedTreeKey(beforeParsed.tree) !== normalizedTreeKey(afterParsed.tree)
  ) {
    throw new SqlFormatVerificationError(
      "formatted SQL parsed to a different statement AST than the original",
    );
  }

  const combined =
    header === "" ? formattedBody : `${header}\n\n${formattedBody}`;

  const result = header === "" ? combined : withBlockHash(combined);

  if (cacheKey !== undefined) {
    formattedCache.set(cacheKey, result);
  }

  return result;
}

/**
 * Formats a rendered `BlockSqlFile` (schema files only) and refreshes its
 * metadata.
 */
export async function formatRenderedSqlFile(
  file: BlockSqlFile,
  options: FormatRenderedSqlOptions = {},
): Promise<BlockSqlFile> {
  if (file.kind !== "schema") {
    return file;
  }

  const contents = await formatRenderedSql(file.contents, options);

  return { ...file, contents, objects: extractSqlObjects(contents) };
}
