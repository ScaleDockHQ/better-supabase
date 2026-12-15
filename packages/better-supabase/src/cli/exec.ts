import { channel } from "node:diagnostics_channel";
import { existsSync } from "node:fs";
import { join } from "node:path";
import { env as processEnv } from "node:process";
import { x } from "tinyexec";

import type { ExecEvent } from "./core/trace.ts";
import type { CliEnv } from "./env.ts";

import { CliError, errorText } from "./core/errors.ts";
import { EXEC_CHANNEL } from "./core/trace.ts";
import { versionAtLeast } from "./doctor/cli-advisors.ts";
import { PROCESS_ENV } from "./env.ts";
import { findUp } from "./supabase-config.ts";

export interface ExecResult {
  readonly code: number;
  readonly stdout: string;
  readonly stderr: string;
}

export interface ExecOptions {
  /** Stops the process when aborted, so Ctrl-C ends a running `supabase` call. */
  readonly signal?: AbortSignal | undefined;
  /**
   * Variables set on top of the run's environment for this process only, such
   * as `PGPASSWORD`, which stays off the command line.
   */
  readonly env?: Readonly<Record<string, string>> | undefined;
}

const NOT_FOUND = 127;

const execChannel = channel(EXEC_CHANNEL);

async function exec(
  command: string,
  args: readonly string[],
  cwd: string,
  env: CliEnv,
  options: ExecOptions,
): Promise<ExecResult> {
  const extra = options.env;

  const childEnv =
    extra === undefined
      ? env[PROCESS_ENV]
      : { ...(env[PROCESS_ENV] ?? processEnv), ...extra };

  const start = performance.now();

  const publish = (result: ExecResult): ExecResult => {
    if (execChannel.hasSubscribers) {
      execChannel.publish({
        command,
        args,
        cwd,
        code: result.code,
        milliseconds: Math.round(performance.now() - start),
      } satisfies ExecEvent);
    }

    return result;
  };

  try {
    const result = await x(command, [...args], {
      nodeOptions: {
        cwd,
        stdio: ["ignore", "pipe", "pipe"],
        ...(childEnv ? { env: { ...childEnv } } : {}),
      },
      ...(options.signal ? { signal: options.signal } : {}),
      throwOnError: false,
    });

    return publish({
      code: result.exitCode ?? 1,
      stdout: result.stdout,
      stderr: result.stderr,
    });
  } catch (error) {
    return publish({ code: NOT_FOUND, stdout: "", stderr: errorText(error) });
  }
}

/** Runs any command with piped output; 127 when it could not start. */
export function runProcess(
  command: string,
  args: readonly string[],
  cwd: string,
  env: CliEnv,
  options: ExecOptions = {},
): Promise<ExecResult> {
  return exec(command, args, cwd, env, options);
}

export type RunProcess = typeof runProcess;

const SIGNAL_NUMBERS: Readonly<Record<string, number>> = {
  SIGHUP: 1,
  SIGINT: 2,
  SIGKILL: 9,
  SIGTERM: 15,
};

const FORWARDED_SIGNALS = ["SIGINT", "SIGTERM"] as const;

export interface InheritedOptions {
  readonly cwd: string;
  readonly env: Readonly<Record<string, string | undefined>>;
}

/**
 * Runs a command on the terminal (stdin, stdout and stderr inherited) and
 * resolves to its exit code, `128 + n` when signal `n` ended it. SIGINT and
 * SIGTERM sent to the CLI go on to the command, so a process manager that
 * signals only the CLI still stops it. 127 when it could not start.
 */
export async function spawnInherited(
  command: string,
  args: readonly string[],
  options: InheritedOptions,
): Promise<number> {
  const running = x(command, [...args], {
    nodeOptions: {
      cwd: options.cwd,
      stdio: "inherit",
      env: { ...options.env },
    },
    throwOnError: false,
  });

  const forwards = FORWARDED_SIGNALS.map((name) => {
    const forward = (): void => {
      running.kill(name);
    };

    process.on(name, forward);

    return () => process.off(name, forward);
  });

  try {
    const result = await running;
    const signal = running.process?.signalCode;

    if (signal) {
      return 128 + (SIGNAL_NUMBERS[signal] ?? 1);
    }

    return result.exitCode ?? NOT_FOUND;
  } catch {
    return NOT_FOUND;
  } finally {
    for (const off of forwards) {
      off();
    }
  }
}

/**
 * `node_modules/.bin/supabase` in `cwd` or a parent, when the project installs
 * the CLI.
 */
function localSupabase(cwd: string): string | undefined {
  const bin = join(
    "node_modules",
    ".bin",
    process.platform === "win32" ? "supabase.cmd" : "supabase",
  );

  const dir = findUp(cwd, (candidate) => existsSync(join(candidate, bin)));

  return dir === undefined ? undefined : join(dir, bin);
}

/**
 * The `Warning:` lines CLI 3.6.0 prints on stderr for every command while the
 * project still opts into the stack engine with `[experimental] stack = true`
 * or `$SUPABASE_EXPERIMENTAL_STACK` (supabase/cli#7847). Both forms keep
 * working until v4, and 3.5.0 rejects the new `[experimental.stack]` table, so
 * a project on 3.3.0 to 3.5.0 needs the old form. Remove this once the floor is
 * 3.6.0.
 */
const STACK_DEPRECATION =
  /^Warning:.*(?:experimental\.stack|SUPABASE_EXPERIMENTAL_STACK).*deprecated.*$/u;

/** `stderr` without the stack opt-in deprecation lines. */
export function withoutStackDeprecation(stderr: string): string {
  if (!stderr.includes("deprecated")) {
    return stderr;
  }

  return stderr
    .split("\n")
    .filter((line) => !STACK_DEPRECATION.test(line.trim()))
    .join("\n");
}

/**
 * Runs the Supabase CLI: `$SUPABASE_BIN`, then the project's
 * `node_modules/.bin/supabase`, then `supabase` on the PATH. It never downloads
 * one; without any it fails with `supabase_cli_missing`.
 */
export async function supabaseCli(
  args: readonly string[],
  cwd: string,
  env: CliEnv,
  options: ExecOptions = {},
): Promise<ExecResult> {
  const command = env.SUPABASE_BIN ?? localSupabase(cwd) ?? "supabase";
  const result = await exec(command, args, cwd, env, options);

  if (result.code === NOT_FOUND && options.signal?.aborted !== true) {
    throw new CliError(
      "supabase_cli_missing",
      `Could not run the Supabase CLI (${command}): ${result.stderr || "not found"}. Install it in the project (pnpm add -D supabase) or set $SUPABASE_BIN.`,
      { suggestion: "pnpm add -D supabase" },
    );
  }

  return { ...result, stderr: withoutStackDeprecation(result.stderr) };
}

/**
 * The Supabase CLI release this version of better-supabase is built and tested
 * on.
 */
export const SUPABASE_CLI_FLOOR = "3.3.0";

/** The release the catalog pins and CI runs, which doctor suggests installing. */
export const SUPABASE_CLI_TESTED = "3.6.0";

const SEMVER = /\d+\.\d+\.\d+/u;

/**
 * The version `supabase --version` prints, or `undefined` when it prints none.
 * Throws `supabase_cli_missing` when no CLI runs.
 */
export async function supabaseCliVersion(
  cwd: string,
  env: CliEnv,
): Promise<string | undefined> {
  const result = await supabaseCli(["--version"], cwd, env);

  return result.code === 0 ? SEMVER.exec(result.stdout)?.[0] : undefined;
}

/**
 * Fails with `supabase_cli_too_old` when `version` is below `minimum`. A
 * version that could not be read passes, because the command's own error is
 * clearer.
 */
export function assertCliVersion(
  version: string | undefined,
  feature: string,
  minimum: string = SUPABASE_CLI_FLOOR,
): void {
  if (version !== undefined && !versionAtLeast(version, minimum)) {
    throw new CliError(
      "supabase_cli_too_old",
      `${feature} needs Supabase CLI ${minimum} or newer, and this project runs ${version}. Update it with \`pnpm add -D supabase@${minimum}\`.`,
      { suggestion: `pnpm add -D supabase@${minimum}` },
    );
  }
}

/**
 * Fails with `supabase_cli_too_old` unless the installed CLI is at least
 * `minimum`.
 */
export async function requireCli(
  feature: string,
  cwd: string,
  env: CliEnv,
  minimum: string = SUPABASE_CLI_FLOOR,
): Promise<void> {
  assertCliVersion(await supabaseCliVersion(cwd, env), feature, minimum);
}

/** The version in `supabase --version` output, if there is one. */
export const parseCliVersion = (output: string): string | undefined =>
  SEMVER.exec(output)?.[0];
