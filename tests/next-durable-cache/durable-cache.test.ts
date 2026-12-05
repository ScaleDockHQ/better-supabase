import { spawn } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { mkdtemp, readFile, rename, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { parseEnv } from "node:util";
import { describe, expect, it } from "vitest";

const ROOT = resolve(import.meta.dirname, "../..");
const APP = join(ROOT, "apps/examples/nextjs");
const NEXT = join(APP, ".next");
const META = join(APP, "src/lib/supabase/generated.meta.js");
const LIBRARY = join(ROOT, "packages/better-supabase/dist/next/index.js");
const RESULTS = resolve(import.meta.dirname, "results.json");
const ENV_FILE = join(ROOT, ".env.development.local");
const PORT = 3917;
const SECRET = "durable-cache-probe-0123456789abcdef";
const ROUTE = "app/api/probe/durable-cache/route";

/**
 * What the probe route answers; see
 * apps/examples/nextjs/src/lib/durable-probe.ts.
 */
interface Probe {
  readonly process: string;
  readonly public: { readonly filledBy: string };
  readonly remote: { readonly filledBy: string };
  readonly kept: { readonly filledBy: string };
  readonly static: { readonly filledBy: string };
  readonly computed: { readonly filledBy: string };
}

interface Durability {
  readonly codeHash: string;
  readonly runtimeEnvVarsRead: readonly string[];
}

/**
 * Whether each reader read an entry another process filled. An entry that
 * outlives several builds keeps the id of the first process, so the rows
 * compare with this process and not with the previous one.
 */
interface Row {
  readonly scenario: string;
  readonly buildMs: number | null;
  /** The code hash of the literal-env probe, the one function with durability. */
  readonly codeHash: string;
  readonly public: boolean;
  readonly remote: boolean;
  /** The `bsb.durableCached()` entry in the durable cache store. */
  readonly kept: boolean;
  /** The `"use cache: remote"` read that names its env var literally. */
  readonly static: boolean;
  /** The same read with the env var read by a computed name. */
  readonly computed: boolean;
  readonly probeMs: number;
}

/** The probe route's cached functions, by the end of their source file. */
const SOURCES = {
  bsb: "src/lib/durable-probe.ts",
  static: "src/lib/durable-probe-static.ts",
  computed: "src/lib/durable-probe-computed.ts",
} as const;

/**
 * The variables better-supabase reads by computed name, and the ones Vercel
 * sets per deployment: none may key an entry unless the app names it.
 */
const NOT_IN_KEY = new Set([
  "SUPABASE_URL",
  "SUPABASE_PUBLISHABLE_KEY",
  "VERCEL_URL",
  "VERCEL_DEPLOYMENT_ID",
  "VERCEL_GIT_COMMIT_SHA",
]);

/**
 * The root env file, with `SUPABASE_JWKS` kept raw: the dotenv parser strips
 * the quotes inside its JSON.
 */
function appEnv(): NodeJS.ProcessEnv {
  const text = readFileSync(ENV_FILE, "utf-8");
  const env: NodeJS.ProcessEnv = { ...parseEnv(text) };
  const jwks = /^SUPABASE_JWKS=(.*)$/m.exec(text)?.[1];

  if (jwks) {
    env["SUPABASE_JWKS"] = jwks;
  }

  return env;
}

function run(args: readonly string[], env: NodeJS.ProcessEnv): Promise<number> {
  const started = performance.now();

  return new Promise((done, fail) => {
    const child = spawn("pnpm", ["exec", "next", ...args], {
      cwd: APP,
      env: { ...process.env, ...env },
      stdio: ["ignore", "ignore", "pipe"],
    });

    let stderr = "";

    child.stderr.on("data", (chunk: Buffer) => {
      stderr += chunk.toString();
    });
    child.on("error", fail);
    child.on("exit", (code) => {
      if (code === 0) {
        done(Math.round(performance.now() - started));
      } else {
        fail(
          new Error(`next ${args.join(" ")} exited ${String(code)}\n${stderr}`),
        );
      }
    });
  });
}

/**
 * Creates and empties the cache tables the Postgres durable cache store reads,
 * with the example's own setup file.
 */
function resetDurableCacheStore(env: NodeJS.ProcessEnv): Promise<void> {
  return new Promise((done, fail) => {
    const child = spawn(
      "node",
      [
        "--input-type=module",
        "-e",
        "const m = await import('./tests/support/postgres-cache-setup.ts'); await m.default();",
      ],
      { cwd: APP, env: { ...process.env, ...env }, stdio: "inherit" },
    );

    child.on("error", fail);
    child.on("exit", (code) => {
      if (code === 0) {
        done();
      } else {
        fail(new Error(`the durable cache store setup exited ${String(code)}`));
      }
    });
  });
}

/** Starts the build, probes once and stops it. */
async function probe(
  env: NodeJS.ProcessEnv,
): Promise<{ answer: Probe; ms: number }> {
  const server = spawn("pnpm", ["exec", "next", "start", "-p", String(PORT)], {
    cwd: APP,
    env: { ...process.env, ...env },
    stdio: "ignore",
  });

  try {
    for (let attempt = 0; attempt < 120; attempt += 1) {
      const started = performance.now();

      const response = await fetch(
        `http://localhost:${String(PORT)}/api/probe/durable-cache`,
        { headers: { authorization: `Bearer ${SECRET}` } },
      ).catch(() => undefined);

      if (response?.ok) {
        // SAFETY: the probe route answers this shape.
        const answer = (await response.json()) as Probe;

        return { answer, ms: Math.round(performance.now() - started) };
      }

      await new Promise((wait) => {
        setTimeout(wait, 250);
      });
    }

    throw new Error("next start did not answer the probe");
  } finally {
    server.kill("SIGTERM");
    await new Promise((stopped) => {
      server.once("exit", stopped);
    });
  }
}

/**
 * The durability Next.js 16.5 recorded for the probe route's cached functions
 * in `file`: a worker names a key into the action's `durability` record, and a
 * function without one is keyed on the build. `undefined` for a file whose
 * functions have none.
 */
async function durability(file: string): Promise<Durability | undefined> {
  const manifest: {
    node: Record<
      string,
      {
        filename?: string;
        durability?: Record<string, Durability>;
        workers: Record<string, { durability?: string }>;
      }
    >;
  } = JSON.parse(
    await readFile(
      join(NEXT, "server/server-reference-manifest.json"),
      "utf-8",
    ),
  );

  let seen = false;

  for (const entry of Object.values(manifest.node)) {
    const worker = entry.workers[ROUTE];

    if (worker && entry.filename?.endsWith(file)) {
      seen = true;

      if (worker.durability !== undefined) {
        return entry.durability?.[worker.durability];
      }
    }
  }

  if (!seen) {
    throw new Error(`${ROUTE} has no cached function from ${file}`);
  }

  return undefined;
}

/** Runs `change`, then puts the file back. */
async function withEdit<T>(
  file: string,
  edit: (text: string) => string,
  body: () => Promise<T>,
): Promise<T> {
  const original = await readFile(file, "utf-8");
  const edited = edit(original);

  if (edited === original) {
    throw new Error(`the edit left ${file} unchanged`);
  }

  await writeFile(file, edited);

  try {
    return await body();
  } finally {
    await writeFile(file, original);
  }
}

const enabled = process.env["NEXT_DURABLE_CACHE"] === "1";

describe.skipIf(!enabled || !existsSync(ENV_FILE))(
  "durable use cache entries on the Next.js example (Next.js 16.5)",
  () => {
    it(
      "keeps an entry across builds only for a function with static env reads",
      async () => {
        const dir = await mkdtemp(join(tmpdir(), "bsb-durable-"));
        const kept = `${NEXT}-before-durable-cache`;

        const env = {
          ...appEnv(),
          BSB_DURABLE_USE_CACHE: "1",
          BSB_REMOTE_CACHE_DIR: dir,
          BSB_KEPT_STORE: "postgres",
          BSB_TAG_PROBE_SECRET: SECRET,
        };

        const rows: Row[] = [];
        let envList: readonly string[] = [];

        const step = async (
          scenario: string,
          build: boolean,
          extra: NodeJS.ProcessEnv = {},
        ): Promise<void> => {
          const buildMs = build ? await run(["build"], env) : null;
          const named = await durability(SOURCES.static);

          if (!named) {
            throw new Error(
              `no durability for ${SOURCES.static}; is the flag on?`,
            );
          }

          // The functions that reach better-supabase and the one that reads
          // its env var by a computed name get none.
          expect(await durability(SOURCES.bsb)).toBeUndefined();
          expect(await durability(SOURCES.computed)).toBeUndefined();

          const { answer, ms } = await probe({ ...env, ...extra });

          envList = named.runtimeEnvVarsRead;
          rows.push({
            scenario,
            buildMs,
            codeHash: named.codeHash,
            public: answer.public.filledBy !== answer.process,
            remote: answer.remote.filledBy !== answer.process,
            kept: answer.kept.filledBy !== answer.process,
            static: answer.static.filledBy !== answer.process,
            computed: answer.computed.filledBy !== answer.process,
            probeMs: ms,
          });
        };

        if (existsSync(NEXT)) {
          await rename(NEXT, kept);
        }

        await resetDurableCacheStore(env);

        try {
          await step("fill", true);
          await step("rebuild, no change", true);
          await withEdit(
            META,
            (text) =>
              text.replace(
                '"note_kind": ["call","meeting","email"]',
                '"note_kind": ["call","meeting","email","visit"]',
              ),
            () => step("migration and gen (a new enum value)", true),
          );
          await withEdit(
            LIBRARY,
            (text) =>
              `${text}\nglobalThis[Symbol.for("bsb.durable-cache.upgrade")] = 1;\n`,
            async () => {
              await step("better-supabase code change", true);
              await step("restart, a listed env var changed", false, {
                PDL_API_KEY: "changed",
              });
              await step("restart, per-deployment Vercel vars changed", false, {
                PDL_API_KEY: "changed",
                VERCEL_URL: "other.vercel.app",
                VERCEL_DEPLOYMENT_ID: "dpl_other",
                VERCEL_GIT_COMMIT_SHA: "0".repeat(40),
              });
            },
          );
        } finally {
          await rm(NEXT, { recursive: true, force: true });

          if (existsSync(kept)) {
            await rename(kept, NEXT);
          }

          await rm(dir, { recursive: true, force: true });
        }

        await writeFile(
          RESULTS,
          `${JSON.stringify({ rows, envVarsInKey: envList.length }, null, 2)}\n`,
        );

        const read = Object.fromEntries(
          rows.map((row) => [
            row.scenario,
            [row.public, row.remote, row.kept, row.static, row.computed],
          ]),
        );

        // Each row is public, remote, kept, static, computed.
        //
        // On Next.js 16.5 a function whose module graph reads an env var by a
        // computed name gets no durability and is keyed on the build. That
        // covers `bsb.public()` and `bsb.remote()` (better-supabase and
        // `@supabase/server` read their env that way) and the computed probe:
        // each build starts them again, and a restart of the same build reads
        // them even after an env var changed. The static probe is keyed on its
        // code hash and on `PDL_API_KEY`, so it survives every build here and
        // misses only when that variable changes.
        //
        // The durable cache entry's key holds the schema hash and the library
        // version, not the build: it survives a rebuild, an app code change
        // and a restart, misses on a new schema hash, and is read again once
        // the schema is back.
        expect(read).toEqual({
          fill: [false, false, false, false, false],
          "rebuild, no change": [false, false, true, true, false],
          "migration and gen (a new enum value)": [
            false,
            false,
            false,
            true,
            false,
          ],
          "better-supabase code change": [false, false, true, true, false],
          "restart, a listed env var changed": [true, true, true, false, true],
          "restart, per-deployment Vercel vars changed": [
            true,
            true,
            true,
            true,
            true,
          ],
        });
        expect(envList).toContain("PDL_API_KEY");
        expect(envList.filter((name) => NOT_IN_KEY.has(name))).toEqual([]);
      },
      30 * 60_000,
    );
  },
);
