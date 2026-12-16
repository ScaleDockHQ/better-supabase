import type { ExecResult } from "../exec.ts";
import type { AdvisorSource, Lint } from "./advisors.ts";

import { SUPABASE_CLI_FLOOR, versionAtLeast } from "../exec.ts";

export type RunSupabase = (
  args: readonly string[],
  options?: { readonly env?: Readonly<Record<string, string>> },
) => Promise<ExecResult>;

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
 * The lints of `supabase issues --output-format json`: one issue per lint with
 * its `affected` objects, each of which becomes one splinter-shaped lint.
 * Throws on another shape, so the caller falls back to splinter.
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
 * The advisors the Supabase CLI reports for a local database, from `supabase
 * issues --type <category>`. `undefined` when the installed CLI is older than
 * the floor or the URL is not local, so the caller falls back to splinter at
 * the pinned commit.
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
    !versionAtLeast(version, SUPABASE_CLI_FLOOR)
  ) {
    return undefined;
  }

  const { url, password } = withoutPassword(options.dbUrl);
  const env = password === undefined ? {} : { env: { PGPASSWORD: password } };

  return {
    describe: `database (supabase issues ${version})`,
    async lints(category) {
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

      if (output.code !== 0) {
        throw new Error(
          `supabase issues exited with ${String(output.code)}: ${output.stderr.trim()}`,
        );
      }

      return parseIssuesOutput(output.stdout);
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
