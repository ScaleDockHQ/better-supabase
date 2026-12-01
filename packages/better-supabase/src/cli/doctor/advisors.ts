import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { dirname, resolve } from "node:path";

import type { Queryable } from "../introspect/source.ts";
import type { TomlTable } from "../supabase-config.ts";

import { CliError } from "../core/errors.ts";
import { request } from "../core/http.ts";
import { tomlGet } from "../supabase-config.ts";

/**
 * Splinter (https://github.com/supabase/splinter), the linter behind the
 * dashboard's Security and Performance Advisors, at the commit of its 2026.11.0
 * release tag. It is downloaded at that commit and checked against the hash
 * instead of bundled (invariant 13), so the lints track Supabase's releases and
 * a moved tag can't change what runs. Splinter has shipped a PostgreSQL license
 * since 2026.11.0.
 */
const SPLINTER_COMMIT = "cc529aa9d3eeffd2e64576c7591e60b22abd205c";

const SPLINTER_SHA256 =
  "e652eb2be316eaf44ad523e8b0e6e76bb4952942be86692811064d0b72402b46";

const SPLINTER_URL: string = `https://raw.githubusercontent.com/supabase/splinter/${SPLINTER_COMMIT}/splinter.sql`;

export type AdvisorCategory = "security" | "performance";

/** One advisor result, as returned by splinter and the Management API. */
export interface Lint {
  readonly name: string;
  readonly title: string;
  readonly level: "ERROR" | "WARN" | "INFO";
  readonly facing: string;
  readonly categories: readonly string[];
  readonly description: string;
  readonly detail: string;
  readonly remediation: string;
  readonly metadata: Readonly<Record<string, unknown>> | null;
  readonly cache_key: string;
}

export interface AdvisorSource {
  /** Where the lints come from, for messages. */
  readonly describe: string;
  lints(category: AdvisorCategory): Promise<readonly Lint[]>;
}

type Fetch = typeof fetch;

function isLint(value: unknown): value is Lint {
  // SAFETY: every field is checked below before value counts as a Lint.
  const lint = value as Partial<Lint> | null;

  return (
    typeof lint === "object" &&
    lint !== null &&
    typeof lint.name === "string" &&
    typeof lint.level === "string" &&
    Array.isArray(lint.categories)
  );
}

export interface ManagementAdvisorOptions {
  readonly projectRef: string;
  readonly accessToken: string;
  readonly apiUrl?: string;
  readonly fetch?: Fetch;
}

/** The hosted project's advisors (`GET /v1/projects/{ref}/advisors/{category}`). */
export function managementAdvisors(
  options: ManagementAdvisorOptions,
): AdvisorSource {
  const base = (options.apiUrl ?? "https://api.supabase.com").replace(
    /\/$/,
    "",
  );

  return {
    describe: `project ${options.projectRef} advisors (Management API)`,
    async lints(category) {
      const url = `${base}/v1/projects/${encodeURIComponent(options.projectRef)}/advisors/${category}`;

      const text = await request(url, {
        what: `Management API ${category} advisors`,
        needs: "read the project's advisors",
        headers: { authorization: `Bearer ${options.accessToken}` },
        ...(options.fetch ? { fetch: options.fetch } : {}),
      });

      // SAFETY: JSON.parse returns any, and lints is checked below.
      const body = JSON.parse(text) as { lints?: unknown };

      if (!Array.isArray(body.lints)) {
        throw new CliError(
          "request_failed",
          `Management API ${category} advisors returned no "lints".`,
        );
      }

      return body.lints.filter(isLint);
    },
  };
}

export interface SplinterOptions {
  /** Directory for the downloaded `splinter.sql`. */
  readonly cacheDir: string;
  readonly fetch?: Fetch;
  /**
   * The schemas the Data API exposes (`[api] schemas` in `config.toml`).
   * splinter's API-exposure lints only report schemas in `pgrst.db_schemas`,
   * which a plain connection leaves unset (splinter then assumes `public`).
   */
  readonly schemas?: readonly string[];
}

/** The `[api] schemas` list of a `config.toml`, when it names any. */
export function apiSchemas(document: TomlTable | undefined): string[] {
  const value = document ? tomlGet(document, ["api", "schemas"]) : undefined;

  if (!Array.isArray(value)) {
    return [];
  }

  return value.filter(
    (schema): schema is string =>
      typeof schema === "string" && schema.trim() !== "",
  );
}

const literal = (value: string): string => `'${value.replaceAll("'", "''")}'`;

/**
 * The read-only transaction splinter runs in, with `pgrst.db_schemas` set
 * first.
 */
export function splinterScript(
  sql: string,
  schemas: readonly string[] = [],
): string {
  const settings =
    schemas.length > 0
      ? `set local pgrst.db_schemas = ${literal(schemas.join(","))};\n`
      : "";

  return `begin read only;\n${settings}${sql}\n;\nrollback;`;
}

const sha256 = (text: string): string =>
  createHash("sha256").update(text).digest("hex");

/** Downloads (once) and verifies the pinned `splinter.sql`. */
async function splinterSql(options: SplinterOptions): Promise<string> {
  const file = resolve(options.cacheDir, `splinter-${SPLINTER_COMMIT}.sql`);

  if (existsSync(file)) {
    const cached = await readFile(file, "utf-8");

    if (sha256(cached) === SPLINTER_SHA256) {
      return cached;
    }
  }

  const text = await request(SPLINTER_URL, {
    what: `Downloading splinter.sql from ${SPLINTER_URL}`,
    ...(options.fetch ? { fetch: options.fetch } : {}),
  });

  if (sha256(text) !== SPLINTER_SHA256) {
    throw new CliError(
      "integrity_failed",
      `splinter.sql from ${SPLINTER_URL} does not match the pinned hash; refusing to run it.`,
    );
  }

  await mkdir(dirname(file), { recursive: true });
  await writeFile(file, text);

  return text;
}

interface QueryResultLike {
  readonly rows?: readonly unknown[];
  readonly fields?: readonly { readonly name: string }[];
}

/** `pg` returns one result per statement for a multi-statement query. */
function lintRows(result: unknown): readonly unknown[] {
  // SAFETY: pg returns one result object, or one per statement for a multi-statement query.
  const results = (
    Array.isArray(result) ? result : [result]
  ) as QueryResultLike[];

  const match = results.find((entry) =>
    entry.fields?.some((field) => field.name === "cache_key"),
  );

  return match?.rows ?? results.at(-1)?.rows ?? [];
}

/**
 * Runs splinter against a database (local stack, `$DATABASE_URL` or
 * `--db-url-stdin`) in a read-only transaction that is rolled back.
 */
export function splinterAdvisors(
  queryable: Queryable,
  describe: string,
  options: SplinterOptions,
): AdvisorSource {
  let all: Promise<readonly Lint[]> | undefined;

  const run = async (): Promise<readonly Lint[]> => {
    const sql = await splinterSql(options);

    const result: unknown = await queryable.query(
      splinterScript(sql, options.schemas),
    );

    return lintRows(result).filter(isLint);
  };

  return {
    describe: `${describe} (splinter ${SPLINTER_COMMIT.slice(0, 7)})`,
    async lints(category) {
      all ??= run();
      const wanted = category.toUpperCase();

      return (await all).filter((lint) => lint.categories.includes(wanted));
    },
  };
}
