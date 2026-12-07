import type { ExecResult } from "../exec.ts";
import type { AdvisorCategory, AdvisorSource, Lint } from "./advisors.ts";

/**
 * The first Supabase CLI release with `--remote=<url>`, which replaced the
 * `--db-url` that v4 removes. An older CLI falls back to splinter.
 */
const REMOTE_FLAG_CLI_VERSION = "3.0.0";

/**
 * The first release with `supabase issues`, which replaces the deprecated `db
 * advisors` (removed in v4).
 */
const ISSUES_CLI_VERSION = "3.5.0";

export type RunSupabase = (
  args: readonly string[],
  options?: { readonly env?: Readonly<Record<string, string>> },
) => Promise<ExecResult>;

const parts = (version: string): number[] =>
  version.split(".").map((part) => Math.trunc(Number(part)) || 0);

/** Whether `version` (`2.84.0`) is at least `minimum`. */
export function versionAtLeast(version: string, minimum: string): boolean {
  const have = parts(version);
  const want = parts(minimum);

  for (let index = 0; index < want.length; index += 1) {
    const difference = (have[index] ?? 0) - (want[index] ?? 0);

    if (difference !== 0) {
      return difference > 0;
    }
  }

  return true;
}

/** A database URL that points at this machine, which is safe to put on argv. */
export function isLoopbackUrl(url: string): boolean {
  try {
    return ["localhost", "127.0.0.1", "[::1]", "::1"].includes(
      new URL(url).hostname,
    );
  } catch {
    return false;
  }
}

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

/** One JSON document, or one lint per line (`--output-format stream-json`). */
function parseBody(text: string): unknown {
  try {
    // SAFETY: JSON.parse returns any, and the caller checks every entry.
    return JSON.parse(text) as unknown;
  } catch (cause) {
    const lines = text
      .split("\n")
      .map((line) => line.trim())
      .filter((line) => line !== "");

    if (lines.length < 2) {
      throw cause;
    }

    // SAFETY: JSON.parse returns any, and the caller checks every entry.
    return lines.map((line) => JSON.parse(line) as unknown);
  }
}

/**
 * The lints of `supabase db advisors -o json`: a list, or an object with
 * `lints`. Workaround for supabase/cli#7899: read one shape once the CLI
 * documents a stable JSON output for `db advisors`.
 */
export function parseAdvisorOutput(text: string): readonly Lint[] {
  // SAFETY: JSON.parse returns any, and each entry is checked below.
  const body = parseBody(text);

  // SAFETY: only `lints` is read, and the result is checked with Array.isArray.
  const wrapped = body as { lints?: unknown } | null;
  const list = Array.isArray(body) ? body : wrapped?.lints;

  if (!Array.isArray(list)) {
    throw new TypeError("supabase db advisors printed no lints");
  }

  const lints = list.filter(isLint);

  if (list.length > 0 && lints.length === 0) {
    throw new TypeError("supabase db advisors printed an unknown lint shape");
  }

  return lints;
}

const LEVELS: Readonly<Record<string, Lint["level"]>> = {
  critical: "ERROR",
  error: "ERROR",
  warning: "WARN",
  warn: "WARN",
  info: "INFO",
};

const isRecord = (value: unknown): value is Readonly<Record<string, unknown>> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

const textOf = (value: unknown): string =>
  typeof value === "string" ? value : "";

/**
 * The lints of `supabase issues --output-format json` (CLI 3.5.0): one issue
 * per lint with its `affected` objects, each of which becomes one
 * splinter-shaped lint. Throws on another shape, so the caller falls back to
 * `db advisors`.
 */
export function parseIssuesOutput(text: string): readonly Lint[] {
  // SAFETY: JSON.parse returns any, and every field is checked below.
  const body = JSON.parse(
    text.slice(Math.max(text.indexOf("{"), 0)),
  ) as unknown;

  if (!isRecord(body) || !Array.isArray(body["issues"])) {
    throw new TypeError("supabase issues printed no issues");
  }

  return body["issues"].flatMap((issue: unknown): Lint[] => {
    if (!isRecord(issue) || typeof issue["id"] !== "string") {
      throw new TypeError("supabase issues printed an unknown issue shape");
    }

    if (issue["source"] !== undefined && issue["source"] !== "lint") {
      return [];
    }

    const affected = Array.isArray(issue["affected"]) ? issue["affected"] : [];

    return affected
      .filter(isRecord)
      .map((item) => ({
        name: textOf(issue["id"]),
        title: textOf(issue["title"]),
        level:
          LEVELS[textOf(item["severity"] ?? issue["severity"]).toLowerCase()] ??
          "WARN",
        facing: "EXTERNAL",
        categories: [textOf(issue["category"]).toUpperCase()],
        description: textOf(issue["description"]),
        detail: textOf(item["detail"]),
        remediation: textOf(item["remediation"] ?? issue["docs_url"]),
        metadata: isRecord(item["metadata"]) ? { ...item["metadata"] } : null,
        cache_key: textOf(item["id"]),
      }));
  });
}

export interface CliAdvisorOptions {
  readonly run: RunSupabase;
  /**
   * A loopback database URL. The CLI gets it without the password, which goes
   * in `PGPASSWORD`, so the password never shows in the process list.
   */
  readonly dbUrl: string;
}

/** `url` without its password, and the password for `PGPASSWORD`. */
function withoutPassword(url: string): {
  readonly url: string;
  readonly password?: string;
} {
  const parsed = new URL(url);

  if (parsed.password === "") {
    return { url };
  }

  const password = decodeURIComponent(parsed.password);

  parsed.password = "";

  return { url: parsed.href, password };
}

/**
 * The advisors the Supabase CLI reports for a local database: `supabase issues
 * --type <category>` from CLI 3.5.0, else `supabase db advisors`, which 3.5.0
 * deprecates. `undefined` when the installed CLI is older than 3.0.0 (it only
 * knows `--db-url`) or the URL is not local, so the caller falls back to
 * splinter at the pinned commit.
 */
export async function cliAdvisors(
  options: CliAdvisorOptions,
): Promise<AdvisorSource | undefined> {
  if (!isLoopbackUrl(options.dbUrl)) {
    return undefined;
  }

  const result = await options.run(["--version"]);
  const version = /\d+\.\d+\.\d+/u.exec(result.stdout)?.[0];

  if (
    result.code !== 0 ||
    version === undefined ||
    !versionAtLeast(version, REMOTE_FLAG_CLI_VERSION)
  ) {
    return undefined;
  }

  const { url, password } = withoutPassword(options.dbUrl);
  const env = password === undefined ? {} : { env: { PGPASSWORD: password } };
  let issues = versionAtLeast(version, ISSUES_CLI_VERSION);

  const advisors = async (
    category: AdvisorCategory,
  ): Promise<readonly Lint[]> => {
    const output = await options.run(
      [
        "db",
        "advisors",
        `--remote=${url}`,
        "--type",
        category,
        "--level",
        "info",
        "-o",
        "json",
      ],
      env,
    );

    if (output.code !== 0) {
      throw new Error(
        `supabase db advisors exited with ${String(output.code)}: ${output.stderr.trim()}`,
      );
    }

    return parseAdvisorOutput(output.stdout);
  };

  return {
    describe: `database (supabase ${issues ? "issues" : "db advisors"} ${version})`,
    async lints(category) {
      if (issues) {
        const output = await options.run(
          [
            "issues",
            `--remote=${url}`,
            "--type",
            category,
            "--output-format",
            "json",
          ],
          env,
        );

        try {
          if (output.code !== 0) {
            throw new Error(
              `supabase issues exited with ${String(output.code)}`,
            );
          }

          return parseIssuesOutput(output.stdout);
        } catch {
          // An unavailable category or a changed shape: `db advisors` still
          // answers on 3.5.0.
          issues = false;
        }
      }

      return advisors(category);
    },
  };
}

/**
 * Tries `primary` first and reads `fallback` when it is missing or fails, so a
 * CLI whose output changes never hides the advisors.
 */
export function withFallback(
  primary: () => Promise<AdvisorSource | undefined>,
  fallback: AdvisorSource,
): AdvisorSource {
  let chosen: Promise<AdvisorSource | undefined> | undefined;

  return {
    describe: fallback.describe,
    async lints(category) {
      chosen ??= primary().catch(() => undefined);
      const cli = await chosen;

      if (cli) {
        try {
          return await cli.lints(category);
        } catch {
          chosen = Promise.resolve(undefined);
        }
      }

      return fallback.lints(category);
    },
  };
}
