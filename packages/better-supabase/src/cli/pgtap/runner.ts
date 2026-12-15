import { mkdir, readdir, readFile, stat, writeFile } from "node:fs/promises";
import { availableParallelism } from "node:os";
import { basename, dirname, extname, join, relative, resolve } from "node:path";

import type { LocalTarget, TemplateContext } from "../db-reset.ts";
import type { PgConnection } from "../db.ts";

import { pgTool } from "../baseline/pg-tools.ts";
import { byCodePoint } from "../compare.ts";
import { CliError, errorText } from "../core/errors.ts";
import {
  CLONE_PREFIX,
  MAIN_DATABASE,
  cloneDatabase,
  dropDatabase,
  listDatabases,
  getDatabaseProperties,
  reopenDatabase,
} from "../database-template.ts";
import { localTarget, templateKey } from "../db-reset.ts";
import { supabaseDir } from "../supabase-config.ts";
import { parseTap, tapProblem } from "./tap.ts";

/**
 * How long a file may run before the runner prints that it is still running.
 * Before CLI 3.6.0 `supabase test db` fails a file that prints nothing for
 * about six minutes with "Owner response unavailable" while Postgres keeps
 * running it (supabase/cli#8001); a line every minute keeps a CI log and any
 * wrapper with an idle limit alive. `supabase test db --jobs` (3.6.0,
 * supabase/cli#8000) runs files at once in one database, so files that lock the
 * same rows or objects can deadlock. The runner gives every shard its own copy
 * and stays for that (ADR 1303).
 */
const HEARTBEAT_MS = 60_000;

/** A file slower than this may be dropped by `supabase test db` before 3.6.0. */
export const STREAM_IDLE_LIMIT_MS = 300_000;

const TEST_EXTENSIONS = new Set([".sql", ".pg"]);

const PGTAP_EXTENSION =
  "create extension if not exists pgtap with schema extensions";

/** Files whose name starts with this run once, before the shards, and commit. */
const SETUP_PREFIX = "000_";

export type CloneSource = "auto" | "template" | "postgres";

export interface PgtapOptions {
  /**
   * Files or folders, relative to the project root; `supabase/tests` by
   * default.
   */
  readonly paths?: readonly string[];
  /** Databases to run files in at once. 1 runs in the main database. */
  readonly shards?: number;
  /** Files that run first, alone, and whose changes the shards inherit. */
  readonly setup?: readonly string[];
  /** Where the shards' databases are copied from. */
  readonly from?: CloneSource;
  /** Where the per-file durations are kept, for ordering the next run. */
  readonly timingsFile?: string;
  readonly signal?: AbortSignal;
}

export interface PgtapFile {
  readonly file: string;
  readonly ok: boolean;
  readonly ms: number;
  readonly tests: number;
  readonly shard: number;
  readonly setup: boolean;
  readonly problem?: string;
}

export interface PgtapResult {
  readonly files: readonly PgtapFile[];
  readonly shards: number;
  /** The database the shards were copied from, or `postgres` for one shard. */
  readonly source: string;
  readonly failed: number;
  readonly tests: number;
  /** Files near the idle limit `supabase test db` has before CLI 3.6.0. */
  readonly slow: readonly string[];
  readonly timings: Readonly<Record<string, number>>;
}

/** Half the cores, at most four: two shards halved a 327-file suite. */
export function defaultShards(cores: number = availableParallelism()): number {
  return Math.max(1, Math.min(4, Math.floor(cores / 2)));
}

async function walk(path: string): Promise<string[]> {
  const info = await stat(path).catch(() => undefined);

  if (info === undefined) {
    throw new CliError("not_found", `${path} does not exist.`);
  }

  if (!info.isDirectory()) {
    return [path];
  }

  const entries = await readdir(path, { withFileTypes: true });

  const nested = await Promise.all(
    entries
      .filter(
        (entry) =>
          entry.isDirectory() ||
          TEST_EXTENSIONS.has(extname(entry.name).toLowerCase()),
      )
      .map((entry) => walk(join(path, entry.name))),
  );

  return nested.flat();
}

/** The test files, relative to the root, in `pg_prove -r` order. */
export async function testFiles(
  root: string,
  paths: readonly string[],
): Promise<readonly string[]> {
  const found = (
    await Promise.all(paths.map((path) => walk(resolve(root, path))))
  ).flat();

  return [
    ...new Set(found.map((file) => relative(root, file).replaceAll("\\", "/"))),
  ].toSorted();
}

/** The setup files: those named, or the ones whose name starts with `000_`. */
export function setupFiles(
  files: readonly string[],
  named: readonly string[] | undefined,
): readonly string[] {
  if (named !== undefined && named.length > 0) {
    const wanted = new Set(named.map((file) => file.replaceAll("\\", "/")));

    return files.filter((file) => wanted.has(file));
  }

  return files.filter((file) => basename(file).startsWith(SETUP_PREFIX));
}

type Timings = Readonly<Record<string, number>>;

async function readTimings(file: string | undefined): Promise<Timings> {
  if (file === undefined) {
    return {};
  }

  try {
    const parsed: unknown = JSON.parse(await readFile(file, "utf-8"));

    return typeof parsed === "object" && parsed !== null
      ? Object.fromEntries(
          Object.entries(parsed).filter(
            (entry): entry is [string, number] => typeof entry[1] === "number",
          ),
        )
      : {};
  } catch {
    return {};
  }
}

/**
 * The files the shards take from one queue, slowest first by the last run, so a
 * long file never starts last. Files without a timing sort as the median.
 */
export function queueOrder(
  files: readonly string[],
  timings: Timings,
): readonly string[] {
  const known = files
    .map((file) => timings[file])
    .filter((ms): ms is number => ms !== undefined)
    .toSorted((a, b) => a - b);

  const median = known[Math.floor(known.length / 2)] ?? 0;

  return files.toSorted(
    (a, b) =>
      (timings[b] ?? median) - (timings[a] ?? median) || byCodePoint(a, b),
  );
}

function databaseUrl(url: string, database: string): string {
  const parsed = new URL(url);
  parsed.pathname = `/${database}`;

  return parsed.toString();
}

const pidOf = (name: string): number | undefined => {
  const match = /^bsb_clone_(\d+)_/u.exec(name);

  return match?.[1] === undefined ? undefined : Number(match[1]);
};

function alive(pid: number): boolean {
  try {
    process.kill(pid, 0);

    return true;
  } catch {
    return false;
  }
}

/** Drops the clones of runs whose process is gone. */
async function dropStaleClones(connection: PgConnection): Promise<void> {
  for (const clone of await listDatabases(connection.client, CLONE_PREFIX)) {
    const pid = pidOf(clone.name);

    if (pid !== undefined && pid !== process.pid && !alive(pid)) {
      await dropDatabase(connection.client, clone.name);
    }
  }
}

interface FileRun {
  readonly file: string;
  readonly setup: boolean;
}

/**
 * Runs the files on shard databases. With one shard the files run in the main
 * database, like `supabase test db`. With more, the setup files run once in a
 * copy of the template (or of the main database), the other shards copy that
 * database, and every shard takes the next file from one queue. The copies are
 * dropped at the end.
 */
export async function runPgtap(
  ctx: TemplateContext,
  options: PgtapOptions,
): Promise<PgtapResult> {
  const start = performance.now();
  const timings: Record<string, number> = {};
  const target: LocalTarget = await localTarget(ctx);
  const paths = options.paths ?? [join(supabaseDir(ctx.root), "tests")];
  const files = await testFiles(ctx.root, paths);

  if (files.length === 0) {
    throw new CliError(
      "not_found",
      `No .sql or .pg files in ${paths.join(", ")}.`,
    );
  }

  const setup = setupFiles(files, options.setup);
  const setupSet = new Set(setup);
  const previous = await readTimings(options.timingsFile);

  const rest = queueOrder(
    files.filter((file) => !setupSet.has(file)),
    previous,
  );

  const shards = Math.max(
    1,
    Math.min(options.shards ?? defaultShards(), rest.length || 1),
  );

  const psql = pgTool("psql", ctx.env);
  const results: PgtapFile[] = [];

  const runFile = async (
    run: FileRun,
    shard: number,
    url: string,
  ): Promise<PgtapFile> => {
    const begin = performance.now();

    const heartbeat = setInterval(() => {
      ctx.log(
        `  still running ${run.file} (${String(Math.round((performance.now() - begin) / 1000))} s)`,
      );
    }, HEARTBEAT_MS);

    try {
      const outcome = await ctx.run(
        psql,
        [
          "--no-psqlrc",
          "--no-align",
          "--quiet",
          "--tuples-only",
          "--pset",
          "pager=off",
          "-v",
          "ON_ERROR_STOP=1",
          "-f",
          join(ctx.root, run.file),
          url,
        ],
        ctx.root,
        ctx.env,
        options.signal === undefined ? {} : { signal: options.signal },
      );

      if (outcome.code === 127) {
        throw new CliError(
          "dependency_missing",
          `db test needs psql: ${outcome.stderr}. Start a stack with --runtime native once (it downloads the Postgres tools), or put psql on the PATH or in $BETTER_SUPABASE_PG_BIN.`,
        );
      }

      const summary = parseTap(outcome.stdout);

      const problem =
        outcome.code === 0
          ? tapProblem(summary)
          : outcome.stderr.trim().split("\n").slice(-2).join(" ") ||
            `psql exited with ${String(outcome.code)}`;

      const ms = Math.round(performance.now() - begin);

      const result: PgtapFile = {
        file: run.file,
        ok: problem === undefined,
        ms,
        tests: summary.passed + summary.failed.length + summary.todo,
        shard,
        setup: run.setup,
        ...(problem === undefined ? {} : { problem }),
      };

      ctx.log(
        `${result.ok ? "ok    " : "FAIL  "}${(ms / 1000).toFixed(1).padStart(6)} s  [${String(shard)}] ${run.file}${problem === undefined ? "" : `: ${problem}`}`,
      );

      return result;
    } finally {
      clearInterval(heartbeat);
    }
  };

  const drain = async (
    queue: string[],
    shard: number,
    url: string,
  ): Promise<void> => {
    for (let file = queue.shift(); file !== undefined; file = queue.shift()) {
      options.signal?.throwIfAborted();
      results.push(await runFile({ file, setup: false }, shard, url));
    }
  };

  /** `supabase test db` installs pgTAP before the files; so does the runner. */
  const installPgtap = async (url: string): Promise<void> => {
    const outcome = await ctx.run(
      psql,
      ["--no-psqlrc", "-v", "ON_ERROR_STOP=1", "-c", PGTAP_EXTENSION, url],
      ctx.root,
      ctx.env,
      options.signal === undefined ? {} : { signal: options.signal },
    );

    if (outcome.code !== 0) {
      throw new CliError(
        "check_failed",
        `Could not install pgTAP: ${outcome.stderr.trim() || `psql exited with ${String(outcome.code)}`}`,
      );
    }
  };

  let source = MAIN_DATABASE;

  if (shards === 1) {
    await installPgtap(target.dbUrl);

    for (const file of setup) {
      results.push(await runFile({ file, setup: true }, 0, target.dbUrl));
    }

    const queue = [...rest];
    const begin = performance.now();
    await drain(queue, 0, target.dbUrl);
    timings["files"] = Math.round(performance.now() - begin);
  } else {
    const connection = await ctx.open(target.adminUrl);
    const clones: string[] = [];

    try {
      await reopenDatabase(connection.client);
      await dropStaleClones(connection);

      const properties = await getDatabaseProperties(
        connection.client,
        MAIN_DATABASE,
      );

      source = await cloneSource(ctx, connection, options.from ?? "auto");

      const name = (index: number): string =>
        `${CLONE_PREFIX}${String(process.pid)}_${String(index)}`;

      let begin = performance.now();
      clones.push(name(0));

      await cloneDatabase(connection.client, {
        source,
        target: name(0),
        busySource: source === MAIN_DATABASE,
        ...(properties === undefined ? {} : { properties }),
      });

      timings["clone"] = Math.round(performance.now() - begin);
      begin = performance.now();
      await installPgtap(databaseUrl(target.dbUrl, name(0)));

      for (const file of setup) {
        results.push(
          await runFile(
            { file, setup: true },
            0,
            databaseUrl(target.dbUrl, name(0)),
          ),
        );
      }

      timings["setup"] = Math.round(performance.now() - begin);
      begin = performance.now();

      for (let index = 1; index < shards; index += 1) {
        clones.push(name(index));

        await cloneDatabase(connection.client, {
          source: name(0),
          target: name(index),
          ...(properties === undefined ? {} : { properties }),
        });
      }

      timings["clones"] = Math.round(performance.now() - begin);
      begin = performance.now();
      const queue = [...rest];

      await Promise.all(
        clones.map((clone, index) =>
          drain(queue, index, databaseUrl(target.dbUrl, clone)),
        ),
      );

      timings["files"] = Math.round(performance.now() - begin);
    } finally {
      const begin = performance.now();

      for (const clone of clones) {
        await dropDatabase(connection.client, clone).catch((cause: unknown) => {
          ctx.log(`Could not drop ${clone}: ${errorText(cause)}`);
        });
      }

      timings["drop"] = Math.round(performance.now() - begin);
      await connection.close().catch(() => undefined);
    }
  }

  if (options.timingsFile !== undefined) {
    const next: Record<string, number> = { ...previous };

    for (const result of results) {
      next[result.file] = result.ms;
    }

    await mkdir(dirname(options.timingsFile), { recursive: true });
    await writeFile(options.timingsFile, `${JSON.stringify(next, null, 2)}\n`);
  }

  timings["total"] = Math.round(performance.now() - start);

  const ordered = results.toSorted((a, b) => byCodePoint(a.file, b.file));

  return {
    files: ordered,
    shards,
    source,
    failed: ordered.filter((file) => !file.ok).length,
    tests: ordered.reduce((sum, file) => sum + file.tests, 0),
    slow: ordered
      .filter((file) => file.ms > STREAM_IDLE_LIMIT_MS)
      .map((file) => file.file),
    timings,
  };
}

/**
 * The database the shards copy: the template that matches the files on disk
 * when there is one (copying it ends no sessions), else the main database.
 */
async function cloneSource(
  ctx: TemplateContext,
  connection: PgConnection,
  from: CloneSource,
): Promise<string> {
  if (from === "postgres") {
    return MAIN_DATABASE;
  }

  const key = await templateKey(ctx.root, { seed: true });

  const found = (await listDatabases(connection.client, key.name)).some(
    (database) => database.name === key.name,
  );

  if (found) {
    return key.name;
  }

  if (from === "template") {
    throw new CliError(
      "not_found",
      `No template matches the migrations and seeds on disk. Run better-supabase db reset or db template save first.`,
    );
  }

  return MAIN_DATABASE;
}
