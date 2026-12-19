import { existsSync, statSync, watch } from "node:fs";
import { stat } from "node:fs/promises";
import { resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";

import type { ResolvedConfig } from "../config/index.ts";
import type { CliContext } from "./core/command.ts";
import type { CommandResult } from "./core/io.ts";

import { CONFIG_DEFAULTS } from "../config/index.ts";
import { errorText } from "./core/errors.ts";

/** Waits `ms`, and returns early without an error when `signal` aborts. */
export const sleep = (
  ms: number,
  signal: AbortSignal | undefined,
): Promise<void> =>
  delay(ms, undefined, signal ? { signal } : {}).catch(() => undefined);

/**
 * The modification time of `file`, or `undefined` when it is unset or
 * unreadable.
 */
export const modifiedTime = (
  file: string | undefined,
): Promise<number | undefined> =>
  file
    ? stat(file).then(
        (stats) => stats.mtimeMs,
        () => undefined,
      )
    : Promise.resolve(undefined);

/** One string that changes when any of `files` is added, removed or modified. */
export const stampFiles = async (files: readonly string[]): Promise<string> =>
  JSON.stringify([files, await Promise.all(files.map(modifiedTime))]);

/**
 * A positive number of milliseconds from `--interval`, `gen.watchInterval` or
 * the default, or an error message to print.
 */
export function parseInterval(
  flag: string | number | undefined,
  configured: number | undefined,
): number | string {
  const interval = Number(
    flag ?? configured ?? CONFIG_DEFAULTS.gen.watchInterval,
  );

  return Number.isFinite(interval) && interval > 0
    ? interval
    : `--interval must be a positive number of milliseconds, got "${flag ?? configured}".`;
}

/**
 * Returns `true` the first time it sees `message` after a different one, so a
 * repeating failure prints once.
 */
export function onceReporter(): (message: string) => boolean {
  let reported = "";

  return (message) => {
    const fresh = message !== "" && message !== reported;
    reported = message;

    return fresh;
  };
}

/** The pause after the last file event before a run starts. */
const DEBOUNCE = 100;

export interface Waker {
  /**
   * Resolves on the next file event (after a short pause for more), once
   * `fallback` milliseconds pass without one, or when the signal aborts.
   */
  readonly wait: (fallback: number) => Promise<void>;
  readonly close: () => void;
}

export interface FileWakerOptions {
  /**
   * Returns `true` when an event for `eventPath` should be ignored (for example
   * a file the watch loop itself just wrote).
   */
  readonly ignore?: (eventPath: string) => boolean;
}

/**
 * Wakes a watch loop when something under `paths` changes. A path that does not
 * exist is skipped; the loop's polling interval still covers it, and so it
 * covers a platform where recursive watching fails.
 */
export function fileWaker(
  paths: readonly string[],
  signal: AbortSignal | undefined,
  options?: FileWakerOptions,
): Waker {
  let pending: (() => void) | undefined;
  let queued = false;
  let timer: NodeJS.Timeout | undefined;

  const wake = (): void => {
    queued = true;
    clearTimeout(timer);

    timer = setTimeout(() => {
      timer = undefined;
      pending?.();
    }, DEBOUNCE);
  };

  const ignore = options?.ignore;

  const watchers = [...new Set(paths.map((path) => resolve(path)))]
    .filter((path) => existsSync(path))
    .flatMap((path) => {
      const isDir = (() => {
        try {
          return statSync(path).isDirectory();
        } catch {
          return false;
        }
      })();

      try {
        return [
          watch(path, { recursive: true }, (_event, filename) => {
            if (ignore !== undefined) {
              const eventPath =
                isDir && filename !== null && filename !== ""
                  ? resolve(path, filename)
                  : path;

              if (ignore(eventPath)) {
                return;
              }
            }

            wake();
          }),
        ];
      } catch {
        return [];
      }
    });

  for (const watcher of watchers) {
    watcher.on("error", () => undefined);
  }

  return {
    wait: (fallback) =>
      new Promise<void>((done) => {
        const finish = (): void => {
          clearTimeout(timeout);
          pending = undefined;
          signal?.removeEventListener("abort", finish);
          queued = false;
          done();
        };

        if (signal?.aborted === true) {
          done();

          return;
        }

        const timeout = setTimeout(finish, fallback);
        signal?.addEventListener("abort", finish, { once: true });
        pending = finish;

        // An event that arrived while a run was going starts the next one.
        if (queued && timer === undefined) {
          finish();
        }
      }),
    close: () => {
      clearTimeout(timer);

      for (const watcher of watchers) {
        watcher.close();
      }
    },
  };
}

export interface WatchLoopOptions {
  readonly interval: number;
  /**
   * What the loop does between rounds; a sleep of `interval` by default. A
   * waker ends it early when a watched file changes.
   */
  readonly wait?: (interval: number) => Promise<void>;
  readonly context: Pick<
    CliContext,
    "configFile" | "emit" | "reloadConfig" | "signal"
  >;
  /**
   * Files whose modification triggers `reloadConfig` (defaults to
   * `[configFile]`). Used by `dev` so edits to modules imported by the config
   * file also reload it.
   */
  readonly configFiles?: () => Promise<readonly string[]> | readonly string[];
  /**
   * Takes the config after its file changed and loaded again. A config that
   * fails to load is reported, and loading is retried the next interval.
   */
  readonly reload: (config: ResolvedConfig) => Promise<void> | void;
  /**
   * One round: the result of a run, or `undefined` when nothing changed. A
   * thrown error counts as a failed run.
   */
  readonly tick: () => Promise<CommandResult | undefined>;
}

/**
 * Runs `tick` every `interval` until the signal aborts, and prints each result
 * through `emit`: the text output, or one NDJSON envelope per run under
 * `--json`. The same failure in a row is printed once.
 */
export async function watchLoop(
  options: WatchLoopOptions,
): Promise<CommandResult> {
  const { interval, context, reload, tick } = options;
  const pause = options.wait ?? ((ms: number) => sleep(ms, context.signal));
  const { configFile, emit, reloadConfig, signal } = context;
  const fresh = onceReporter();

  const stampConfig = async (): Promise<string> => {
    if (options.configFiles !== undefined) {
      return stampFiles(await options.configFiles());
    }

    return String(await modifiedTime(configFile));
  };

  let stamp = await stampConfig();

  const failed = (cause: unknown): CommandResult => ({
    code: 1,
    error: errorText(cause),
  });

  const report = (result: CommandResult): void => {
    if (result.code === 0) {
      fresh("");
      emit(result);
    } else if (fresh(result.error ?? `exited with code ${result.code}`)) {
      emit(result);
    }
  };

  const aborted = (): boolean => signal?.aborted === true;

  while (!aborted()) {
    const changed = await stampConfig();

    if (reloadConfig && changed !== stamp) {
      try {
        await reload(await reloadConfig());
        stamp = await stampConfig();
      } catch (cause) {
        report(failed(cause));
        await pause(interval);
        continue;
      }
    }

    const result = await tick().catch(failed);

    if (result) {
      report(result);
    }

    await pause(interval);
  }

  return { code: 0, streamed: true };
}
