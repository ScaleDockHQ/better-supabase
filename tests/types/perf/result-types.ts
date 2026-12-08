/**
 * Measures what explicit, generated result types could save against `Payload`
 * inference in repository calls (ADR 1315). It is a measurement, not a gate:
 * `node result-types.ts` prints a JSON report and a summary. The gate on the
 * current cost is the `results` entry of `bench.ts`.
 *
 * For each schema size it generates a synthetic snapshot, runs `gen`, and
 * checks programs of repository calls with `tsc --extendedDiagnostics` in two
 * modes against two copies of the built package:
 *
 * - `payload`: the package as built, so results come from `Payload<M, T, A>`.
 * - `explicit`: the same package with `Payload` short-circuited by a `returns`
 *   key, and each call passes a hand-written result interface. This is the
 *   upper bound of what generated result types could save: the arguments are
 *   still checked, only the result is not computed.
 *
 * Options: `--sizes 40,150,500`, `--runs 3` (the check time and memory are
 * medians), `--out <file>` for the JSON report, `--work <folder>` and `--keep`
 * to keep the generated programs.
 */
import { execFileSync, spawnSync } from "node:child_process";
import {
  cpSync,
  mkdirSync,
  readFileSync,
  readdirSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { parseArgs } from "node:util";
import ts from "typescript";

import type { Mode, QueryKind } from "./result-queries.ts";

import {
  buildSchema,
  CALLS,
  RESULTS_CONFIG,
  equalityProgram,
  MIXED,
  program,
  QUERY_KINDS,
  callsOf,
} from "./result-queries.ts";

const { values: options } = parseArgs({
  options: {
    sizes: { type: "string", default: "40,150,500" },
    runs: { type: "string", default: "3" },
    out: { type: "string" },
    work: { type: "string" },
    keep: { type: "boolean", default: false },
  },
});

const here = import.meta.dirname;

const work = options.work ?? join(here, "tmp", "result-types");

const require = createRequire(import.meta.url);
const packageRoot = dirname(require.resolve("better-supabase/package.json"));
const cli = join(packageRoot, "bin", "better-supabase.js");

const tsc7 = join(
  dirname(
    createRequire(join(here, "../ts-7/package.json")).resolve(
      "typescript/package.json",
    ),
  ),
  "bin",
  "tsc",
);

const RUNS = Number(options.runs);

const SIZES = options.sizes.split(",").map(Number);

// ---------------------------------------------------------------------------
// Packages: a copy as built and a copy with the `returns` short-circuit

const PAYLOAD_HEAD =
  "type Payload<M extends AnyModels, T extends keyof M, A> = A extends {\n  readonly include: unknown;";

const READ_OPTIONS_HEAD =
  "interface ReadOptions<M extends AnyModels, T extends keyof M> extends ApiRequestParams {";

function preparePackages(): void {
  for (const mode of ["payload", "explicit"] as const) {
    const target = join(work, "lib", mode);
    mkdirSync(target, { recursive: true });
    cpSync(join(packageRoot, "dist"), join(target, "dist"), {
      recursive: true,
    });
    cpSync(join(packageRoot, "package.json"), join(target, "package.json"));
    symlinkSync(
      join(packageRoot, "node_modules"),
      join(target, "node_modules"),
    );

    if (mode === "explicit") {
      const dist = join(target, "dist");

      const file = readdirSync(dist).find(
        (entry) =>
          entry.endsWith(".d.ts") &&
          readFileSync(join(dist, entry), "utf-8").includes(PAYLOAD_HEAD),
      );

      if (!file) {
        throw new Error("no declaration file holds the Payload type");
      }

      const text = readFileSync(join(dist, file), "utf-8");

      const patched = text
        .replace(
          PAYLOAD_HEAD,
          "type Payload<M extends AnyModels, T extends keyof M, A> = A extends { readonly returns: infer R } ? R : A extends {\n  readonly include: unknown;",
        )
        .replace(
          READ_OPTIONS_HEAD,
          `${READ_OPTIONS_HEAD}\n  readonly returns?: unknown;`,
        );

      if (
        patched.split("readonly returns").length -
          text.split("readonly returns").length !==
        2
      ) {
        throw new Error(
          "the explicit patch did not apply to Payload and ReadOptions",
        );
      }

      writeFileSync(join(dist, file), patched);
    }
  }
}

function tsconfig(directory: string, mode: Mode, file: string): string {
  const path = join(directory, `tsconfig.${file}.${mode}.json`);
  writeFileSync(
    path,
    JSON.stringify({
      compilerOptions: {
        strict: true,
        exactOptionalPropertyTypes: true,
        module: "nodenext",
        moduleResolution: "nodenext",
        target: "es2024",
        lib: ["ES2024", "DOM"],
        types: [],
        allowImportingTsExtensions: true,
        skipLibCheck: true,
        noEmit: true,
        paths: {
          "better-supabase": [`../lib/${mode}/dist/index.d.ts`],
          "better-supabase/*": [`../lib/${mode}/dist/*/index.d.ts`],
        },
      },
      files: [`${file}.ts`],
    }),
  );

  return path;
}

// ---------------------------------------------------------------------------
// Measuring

interface Measurement {
  readonly instantiations: number;
  readonly types: number;
  /** Median seconds of `RUNS` runs. */
  readonly checkTime: number;
  /** Median, in kilobytes, when the compiler reports it. */
  readonly memory: number | null;
  readonly errors: readonly string[];
}

const median = (values: readonly number[]): number => {
  const sorted = values.toSorted((a, b) => a - b);

  return sorted[Math.floor(sorted.length / 2)] ?? 0;
};

interface Run {
  readonly instantiations: number;
  readonly types: number;
  readonly checkTime: number;
  readonly memory: number | null;
  readonly errors: readonly string[];
}

function runOnce(project: string): Run {
  const result = spawnSync(
    process.execPath,
    [tsc7, "-p", project, "--extendedDiagnostics", "--pretty", "false"],
    { encoding: "utf-8", maxBuffer: 64 * 1024 * 1024 },
  );

  const output = `${result.stdout}${result.stderr}`;

  const read = (label: string): string | null =>
    new RegExp(`^${label}:\\s+(\\S+)`, "m").exec(output)?.[1] ?? null;

  return {
    instantiations: Number(read("Instantiations")),
    types: Number(read("Types")),
    checkTime: Number((read("Check time") ?? "0").replace(/s$/, "")),
    memory: read("Memory used")
      ? Number((read("Memory used") ?? "0").replace(/K$/, ""))
      : null,
    errors: output
      .split("\n")
      .filter((line) => /error TS\d+/.test(line))
      .map((line) => line.trim()),
  };
}

function summarize(runs: readonly Run[]): Measurement {
  const first = runs[0];

  if (!first) {
    throw new Error("no runs");
  }

  const memories = runs.flatMap((run) =>
    run.memory === null ? [] : [run.memory],
  );

  return {
    instantiations: first.instantiations,
    types: first.types,
    checkTime: median(runs.map((run) => run.checkTime)),
    memory: memories.length > 0 ? median(memories) : null,
    errors: first.errors,
  };
}

function measure(project: string): Measurement {
  return summarize(Array.from({ length: RUNS }, () => runOnce(project)));
}

/**
 * Both modes in turn, so load on the machine falls on both alike: the large
 * programs are the ones whose check time is compared.
 */
function measurePair(
  projects: Readonly<Record<Mode, string>>,
): Readonly<Record<Mode, Measurement>> {
  const runs: Record<Mode, Run[]> = { payload: [], explicit: [] };

  for (let run = 0; run < RUNS * 2 + 1; run += 1) {
    runs.payload.push(runOnce(projects.payload));
    runs.explicit.push(runOnce(projects.explicit));
  }

  return {
    payload: summarize(runs.payload),
    explicit: summarize(runs.explicit),
  };
}

// ---------------------------------------------------------------------------
// Editor latency, through the TypeScript 6 language service

/** Median milliseconds after an edit to the file, and the first check. */
interface EditorTimes {
  /** The first semantic check of the file after the service starts. */
  readonly cold: number;
  /** Semantic diagnostics of the edited file. */
  readonly diagnostics: number;
  /** Completions inside the `select` array of a call with an include. */
  readonly completions: number;
  /** Hover on the result of that call. */
  readonly quickInfo: number;
}

const EDITS = 7;

type EditorRequest = "diagnostics" | "completions" | "quickInfo";

function editorLatency(directory: string, mode: Mode): EditorTimes {
  const parsed = ts.getParsedCommandLineOfConfigFile(
    join(directory, `tsconfig.mixed.${mode}.json`),
    {},
    {
      ...ts.sys,
      onUnRecoverableConfigFileDiagnostic: (diagnostic) => {
        throw new Error(
          ts.flattenDiagnosticMessageText(diagnostic.messageText, "\n"),
        );
      },
    },
  );

  if (!parsed) {
    throw new Error("no tsconfig for the editor measurement");
  }

  const file = join(directory, "mixed.ts");
  const original = readFileSync(file, "utf-8");
  let text = original;
  let version = 0;

  const host: ts.LanguageServiceHost = {
    getCompilationSettings: () => parsed.options,
    getScriptFileNames: () => parsed.fileNames,
    getScriptVersion: (path) => (path === file ? String(version) : "0"),
    getScriptSnapshot: (path) => {
      const content = path === file ? text : ts.sys.readFile(path);

      return content === undefined
        ? undefined
        : ts.ScriptSnapshot.fromString(content);
    },
    getCurrentDirectory: () => directory,
    getDefaultLibFileName: (options) => ts.getDefaultLibFilePath(options),
    fileExists: (path) => ts.sys.fileExists(path),
    readFile: (path) => ts.sys.readFile(path),
    readDirectory: (...args) => ts.sys.readDirectory(...args),
    directoryExists: (path) => ts.sys.directoryExists(path),
    getDirectories: (path) => ts.sys.getDirectories(path),
  };

  const service = ts.createLanguageService(host, ts.createDocumentRegistry());
  const marker = 'select: ["id", "name", "createdAt"], include: { parent';
  const call = original.indexOf(marker);
  const inSelect = call + 'select: ["'.length;
  const result = original.lastIndexOf("const r", call) + "const ".length;

  const time = (task: () => void): number => {
    const started = performance.now();
    task();

    return performance.now() - started;
  };

  let first: readonly ts.Diagnostic[] = [];

  const cold = time(() => {
    first = service.getSemanticDiagnostics(file);
  });

  if (first.length > 0) {
    throw new Error(
      `the editor program has errors: ${ts.flattenDiagnosticMessageText(first[0]?.messageText, "\n")}`,
    );
  }

  const samples: Record<EditorRequest, number[]> = {
    diagnostics: [],
    completions: [],
    quickInfo: [],
  };

  for (let edit = 0; edit < EDITS; edit += 1) {
    for (const kind of ["completions", "quickInfo", "diagnostics"] as const) {
      // An edit at the end keeps the positions and starts a new program.
      version += 1;
      text = `${original}// edit ${String(version)}\n`;
      samples[kind].push(
        time(() => {
          switch (kind) {
            case "completions": {
              service.getCompletionsAtPosition(file, inSelect, {});
              break;
            }

            case "quickInfo": {
              service.getQuickInfoAtPosition(file, result);
              break;
            }

            case "diagnostics": {
              service.getSemanticDiagnostics(file);
              break;
            }

            default: {
              const unreachable: never = kind;

              throw new Error(`unknown request ${String(unreachable)}`);
            }
          }
        }),
      );
    }
  }

  service.dispose();
  const round = (value: number): number => Number(value.toFixed(1));

  return {
    cold: round(cold),
    diagnostics: round(median(samples.diagnostics)),
    completions: round(median(samples.completions)),
    quickInfo: round(median(samples.quickInfo)),
  };
}

interface KindResult {
  readonly calls: number;
  readonly payload: Measurement;
  readonly explicit: Measurement;
  /** Instantiations per call over the empty program. */
  readonly perCall: Readonly<Record<Mode, number>>;
}

interface SizeResult {
  readonly tables: number;
  readonly wide: readonly number[];
  readonly genSeconds: number;
  readonly empty: Readonly<Record<Mode, Measurement>>;
  readonly mixed: Readonly<Record<Mode, Measurement>> & {
    readonly calls: number;
  };
  /** The mixed kinds over nearly every table, for a check time above noise. */
  readonly large: Readonly<Record<Mode, Measurement>> & {
    readonly calls: number;
  };
  readonly kinds: Readonly<Record<string, KindResult>>;
  readonly equality: readonly string[];
  readonly limits: Limits;
  readonly editor: Readonly<Record<Mode, EditorTimes>>;
}

/** The deepest include chain and the widest fan-out that check without errors. */
interface Limits {
  readonly depth: Readonly<Record<Mode, number>>;
  readonly depthError: string | null;
  readonly fanOut: Readonly<Record<Mode, number>>;
}

/** The deepest include chain that checked, and the first error past it. */
interface Deepest {
  readonly depth: number;
  readonly error: string | null;
}

/** Chain depths and fan-out widths the limit probe tries. */
const DEPTHS = [16, 18, 20, 22, 24, 26, 28, 30, 32] as const;
const FAN_OUTS = [32, 64, 128, 256, 400] as const;

function measureSize(tables: number): SizeResult {
  const directory = join(work, `s${String(tables)}`);
  mkdirSync(directory, { recursive: true });
  const { schema, catalog } = buildSchema(tables);
  writeFileSync(join(directory, "snapshot.json"), JSON.stringify(catalog));
  writeFileSync(
    join(directory, "better-supabase.config.json"),
    JSON.stringify(RESULTS_CONFIG),
  );
  const started = performance.now();
  execFileSync(process.execPath, [cli, "gen", "--cwd", directory], {
    stdio: "pipe",
  });
  const genSeconds = Number(((performance.now() - started) / 1000).toFixed(2));

  const check = (file: string, source: string, mode: Mode): Measurement => {
    writeFileSync(join(directory, `${file}.ts`), source);

    return measure(tsconfig(directory, mode, file));
  };

  const empty = {
    payload: check("empty", program(schema, [], "payload"), "payload"),
    explicit: check("empty", program(schema, [], "explicit"), "explicit"),
  };

  const mixedCalls = MIXED.flatMap((kind) => callsOf(schema, kind));

  const mixed = {
    calls: mixedCalls.length,
    payload: check("mixed", program(schema, mixedCalls, "payload"), "payload"),
    explicit: check(
      "mixed",
      program(schema, mixedCalls, "explicit"),
      "explicit",
    ),
  };

  /** Tables in the parent chain; the fan-outs need one per embed. */
  const chainTables = tables - 1 - schema.wide.length;

  const largeCalls = MIXED.flatMap((kind) =>
    callsOf(schema, kind, Math.min(chainTables - 5, 480)),
  );

  const project = (mode: Mode): string => {
    writeFileSync(
      join(directory, `large-${mode}.ts`),
      program(schema, largeCalls, mode),
    );

    return tsconfig(directory, mode, `large-${mode}`);
  };

  const large = {
    calls: largeCalls.length,
    ...measurePair({
      payload: project("payload"),
      explicit: project("explicit"),
    }),
  };

  console.error(
    `${String(tables)} tables, ${String(large.calls)} calls: ${String(large.payload.instantiations)} vs ${String(large.explicit.instantiations)} instantiations, ${String(large.payload.checkTime)}s vs ${String(large.explicit.checkTime)}s`,
  );

  const kinds: Record<string, KindResult> = {};

  for (const kind of QUERY_KINDS.filter(
    (kind) =>
      !kind.startsWith("fanOut") ||
      Number(kind.slice("fanOut".length)) <= chainTables,
  )) {
    const calls = callsOf(schema, kind);
    const payload = check(kind, program(schema, calls, "payload"), "payload");

    const explicit = check(
      kind,
      program(schema, calls, "explicit"),
      "explicit",
    );

    kinds[kind] = {
      calls: calls.length,
      payload,
      explicit,
      perCall: {
        payload: Math.round(
          (payload.instantiations - empty.payload.instantiations) /
            calls.length,
        ),
        explicit: Math.round(
          (explicit.instantiations - empty.explicit.instantiations) /
            calls.length,
        ),
      },
    };
    console.error(
      `${String(tables)} tables, ${kind}: ${String(kinds[kind].perCall.payload)} vs ${String(kinds[kind].perCall.explicit)} per call, ${payload.checkTime}s vs ${explicit.checkTime}s, errors ${String(payload.errors.length)}/${String(explicit.errors.length)}`,
    );
  }

  const equalityCalls = Object.keys(kinds).flatMap((kind) =>
    // SAFETY: the keys of `kinds` are the measured kind names.
    callsOf(schema, kind as QueryKind).slice(0, 1),
  );

  const equality = check(
    "equality",
    equalityProgram(schema, equalityCalls),
    "payload",
  ).errors;

  const probe = (kind: QueryKind, mode: Mode): readonly string[] => {
    const calls = callsOf(schema, kind).slice(0, 1);
    writeFileSync(join(directory, "probe.ts"), program(schema, calls, mode));

    const result = spawnSync(
      process.execPath,
      [tsc7, "-p", tsconfig(directory, mode, "probe"), "--pretty", "false"],
      { encoding: "utf-8", maxBuffer: 64 * 1024 * 1024 },
    );

    return `${result.stdout}${result.stderr}`
      .split("\n")
      .filter((line) => /error TS\d+/.test(line));
  };

  const deepest = (mode: Mode): Deepest => {
    let passed = 0;

    for (const depth of DEPTHS) {
      if (depth + 4 > chainTables) {
        break;
      }

      const errors = probe(`deep${String(depth)}`, mode);

      if (errors.length > 0) {
        return {
          depth: passed,
          error: errors[0]?.replace(/^.*?error /, "").slice(0, 160) ?? null,
        };
      }

      passed = depth;
    }

    return { depth: passed, error: null };
  };

  const widest = (mode: Mode): number => {
    let passed = 0;

    for (const width of FAN_OUTS) {
      if (
        width > chainTables ||
        probe(`fanOut${String(width)}`, mode).length > 0
      ) {
        break;
      }

      passed = width;
    }

    return passed;
  };

  const depthPayload = deepest("payload");

  const limits: Limits = {
    depth: { payload: depthPayload.depth, explicit: deepest("explicit").depth },
    depthError: depthPayload.error,
    fanOut: { payload: widest("payload"), explicit: widest("explicit") },
  };

  console.error(`${String(tables)} tables, limits: ${JSON.stringify(limits)}`);

  // The mixed program again, for the language service.
  writeFileSync(
    join(directory, "mixed.ts"),
    program(schema, mixedCalls, "payload"),
  );
  const editorPayload = editorLatency(directory, "payload");
  writeFileSync(
    join(directory, "mixed.ts"),
    program(schema, mixedCalls, "explicit"),
  );

  const editor = {
    payload: editorPayload,
    explicit: editorLatency(directory, "explicit"),
  };

  console.error(`${String(tables)} tables, editor: ${JSON.stringify(editor)}`);

  return {
    tables,
    wide: schema.wide,
    genSeconds,
    empty,
    mixed,
    large,
    kinds,
    equality,
    limits,
    editor,
  };
}

rmSync(work, { recursive: true, force: true });

mkdirSync(work, { recursive: true });

// The programs import `@supabase/supabase-js` from this workspace.
symlinkSync(join(here, "node_modules"), join(work, "node_modules"));

preparePackages();

const results = SIZES.map((tables) => {
  console.error(`measuring ${String(tables)} tables`);

  return measureSize(tables);
});

const report = JSON.stringify({ runs: RUNS, calls: CALLS, results }, null, 2);
const out = options.out;

if (out) {
  writeFileSync(out, `${report}\n`);
} else {
  console.log(report);
}

if (!options.keep) {
  rmSync(work, { recursive: true, force: true });
}
