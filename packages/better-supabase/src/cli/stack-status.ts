import type { CliEnv } from "./env.ts";
import type { ExecOptions } from "./exec.ts";

import { CliError } from "./core/errors.ts";
import { PROCESS_ENV } from "./env.ts";
import { supabaseCli } from "./exec.ts";
import { readSupabaseConfig, stackEngine } from "./supabase-config.ts";

export interface StackStatus {
  readonly [key: string]: unknown;
}

export type StackStatusResult =
  | { readonly ok: true; readonly status: StackStatus }
  | { readonly ok: false; readonly code: number };

/** Parses the JSON object `supabase status` prints after any progress lines. */
export function parseStackStatus(stdout: string): StackStatus | undefined {
  const start = stdout.indexOf("{");

  if (start === -1) {
    return undefined;
  }

  const parsed: unknown = JSON.parse(stdout.slice(start));

  return typeof parsed === "object" && parsed !== null && !Array.isArray(parsed)
    ? { ...parsed }
    : undefined;
}

/**
 * The local stack's URLs and keys from `supabase status`. The stack engine
 * (`[experimental] stack`, or `[experimental.stack] enabled` from CLI 3.6.0)
 * prints them with `--env --output-format json`, which also skips the linked
 * project lookup that plain `status` makes since CLI 3.5.0 (a Management API
 * call on a branch-linked checkout). The legacy Docker engine only knows `-o
 * json`, so that form is the fallback. `stack` asks for a named stack
 * (`supabase status --stack <name>`). Workaround for supabase/cli#7899: drop
 * the `-o json` fallback once the legacy engine is gone (CLI v4).
 */
export async function getStackStatus(
  root: string,
  env: CliEnv,
  options: ExecOptions & { readonly stack?: string } = {},
): Promise<StackStatusResult> {
  const named = options.stack === undefined ? [] : ["--stack", options.stack];
  const stack = ["status", ...named, "--env", "--output-format", "json"];
  const legacy = ["status", ...named, "-o", "json"];

  // A project that turns the stack engine off asks the legacy form first.
  const engine = stackEngine(
    await readSupabaseConfig(root).catch(() => undefined),
    env[PROCESS_ENV] ?? {},
  );

  const [first, second] = engine === false ? [legacy, stack] : [stack, legacy];
  let result = await supabaseCli(first, root, env, options);

  if (result.code !== 0) {
    const fallback = await supabaseCli(second, root, env, options);

    if (fallback.code === 0) {
      result = fallback;
    }
  }

  if (result.code !== 0) {
    return { ok: false, code: result.code };
  }

  const status = parseStackStatus(result.stdout);

  if (!status) {
    throw new CliError(
      "supabase_cli_failed",
      "supabase status printed no JSON.",
    );
  }

  return { ok: true, status };
}
