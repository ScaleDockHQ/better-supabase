// Every committed file a command writes, in one list: what can make it stale,
// where it lives, and the commands that write and check it. `pnpm regen`
// (scripts/regen.ts) runs the writers and `pnpm check` (scripts/check-changed.ts)
// runs the checks of the entries a change reaches. `artifact-registry.test.ts`
// fails when a `*:check` script, a generated file or a command has no entry.
import { matchesGlob } from "node:path";

/** A command, run from `cwd` (relative to the repo root, default the root). */
export interface Command {
  readonly run: readonly [string, ...string[]];
  readonly cwd?: string;
  readonly env?: Readonly<Record<string, string>>;
}

/**
 * What an entry needs besides the checkout: `database` the local stack (`pnpm
 * supabase:start`), `build` the built library (`dist`, a Turbo cache hit when
 * nothing changed), `ci` numbers measured on the CI machine.
 */
export type Need = "build" | "ci" | "database";

export interface Artifact {
  readonly name: string;
  /** What the files hold, in a few words. */
  readonly summary: string;
  /**
   * `generated` files are a pure function of their inputs; `baseline` files
   * record a measurement or a ratchet, so a plain `pnpm regen` never rewrites
   * them without being asked.
   */
  readonly kind: "baseline" | "generated";
  /** Globs of the files that can make the outputs stale. */
  readonly inputs: readonly string[];
  /** Files the input globs match that the outputs do not depend on. */
  readonly excludes?: readonly string[];
  /** Globs of the files the write command writes. */
  readonly outputs: readonly string[];
  readonly write: Command;
  readonly check: Command;
  readonly needs: readonly Need[];
  /**
   * The artifact of the CI run that holds this entry's numbers
   * (scripts/fetch-ci-baselines.ts). `pnpm regen <name>` downloads it, because
   * a local measurement is a guess; `write` stays the local command that only
   * lowers numbers.
   */
  readonly ciArtifact?: string;
  /**
   * The check's time on the 4 CPU container, in seconds, or none when it was
   * not timed there (CI numbers, the database). `pnpm check` runs it for a
   * changed input only within `HOOK_BUDGET_SECONDS`; a changed output always
   * runs it.
   */
  readonly checkSeconds?: number;
}

/** The most an input change may add to `pnpm check` for one entry. */
export const HOOK_BUDGET_SECONDS = 20;

const LIB = "packages/better-supabase";

/**
 * A root script. `run` is spelled out because pnpm runs its own command of the
 * same name first: `pnpm catalog` manages dependency catalogs.
 */
const pnpm = (...run: string[]): Command => ({ run: ["pnpm", "run", ...run] });

/** A script of `workspace`, through `run` for the same reason. */
const script = (workspace: string, ...run: string[]): Command => ({
  run: ["pnpm", "--filter", workspace, "run", ...run],
});

const lib = (...run: string[]): Command => script("better-supabase", ...run);

const libTests = (
  env: Record<string, string>,
  ...files: string[]
): Command => ({
  run: [
    "pnpm",
    "--filter",
    "better-supabase",
    "exec",
    "vitest",
    "run",
    "--project",
    "unit",
    ...files,
  ],
  env,
});

/** The CLI from source, so a check never reads a stale `dist`. */
const cli = (cwd: string, ...args: string[]): Command => ({
  run: ["node", relativeBin(cwd), ...args],
  cwd,
});

function relativeBin(cwd: string): string {
  const depth = cwd.split("/").length;

  return cwd === "."
    ? `${LIB}/src/cli/bin.ts`
    : `${"../".repeat(depth)}${LIB}/src/cli/bin.ts`;
}

/**
 * Every test that writes a file under `tests/sql/__golden__` (the test checks
 * it).
 */
const GOLDEN_TESTS = [
  "tests/sql/render-golden.test.ts",
  "tests/sql/render-golden-1.test.ts",
  "tests/sql/render-golden-2.test.ts",
  "tests/sql/app-tables.test.ts",
  "tests/sql/modules/direct-approver.test.ts",
  "tests/sql/modules/membership-roles.test.ts",
  "tests/sql/modules/sessions.test.ts",
  "tests/sql/modules/timeline-sources.test.ts",
];

const PRACTICES_TESTS = [
  "tests/sql/practices.test.ts",
  "tests/sql/static-ddl.test.ts",
];

/**
 * In the order `pnpm regen` runs them: an entry comes after every entry whose
 * outputs it reads (the test checks it).
 */
export const ARTIFACTS: readonly Artifact[] = [
  {
    name: "pg-node-fields",
    summary: "the parse tree fields the schema reader walks",
    kind: "generated",
    inputs: ["pnpm-lock.yaml", `${LIB}/scripts/gen-pg-node-fields.ts`],
    outputs: [`${LIB}/src/cli/schema-reader/node-fields.generated.ts`],
    write: lib("gen:pg-node-fields"),
    check: lib("gen:pg-node-fields", "--check"),
    needs: [],
    checkSeconds: 0.1,
  },
  {
    name: "block-permissions",
    summary:
      "generated permission operations, scopes, default grants and SQL registry from block *-meta.ts declarations",
    kind: "generated",
    inputs: [
      `${LIB}/src/sql/block-permissions.ts`,
      `${LIB}/src/sql/modules/*-meta.ts`,
      "scripts/build-block-permissions.ts",
    ],
    outputs: [
      `${LIB}/src/sql/modules/block-permissions.generated.ts`,
      `${LIB}/src/sql/block-registry.generated.ts`,
    ],
    write: pnpm("block-permissions"),
    check: pnpm("block-permissions:check"),
    needs: [],
    checkSeconds: 0.2,
  },
  {
    name: "emoji-data",
    summary: "the RGI emoji table",
    kind: "generated",
    inputs: ["pnpm-lock.yaml", `${LIB}/scripts/gen-emoji-data.ts`],
    outputs: [`${LIB}/src/text/emoji-data.ts`],
    write: lib("gen:emoji-data"),
    check: lib("gen:emoji-data", "--check"),
    needs: [],
    checkSeconds: 0.1,
  },
  {
    name: "workflow-ddl",
    summary: "the Supabase World DDL from @workflow/world-postgres",
    kind: "generated",
    inputs: ["pnpm-lock.yaml", `${LIB}/scripts/gen-workflow-ddl.ts`],
    outputs: [`${LIB}/src/sql/modules/workflow-sdk-world-ddl.generated.ts`],
    write: lib("gen:workflow-ddl"),
    check: lib("gen:workflow-ddl", "--check"),
    needs: ["database"],
  },
  {
    name: "exports",
    summary: "the export snapshot of every subpath",
    kind: "generated",
    inputs: [`${LIB}/package.json`, `${LIB}/src/**/index.ts`],
    outputs: [`${LIB}/api/exports.json`],
    write: libTests({}, "tests/exports.test.ts", "--update"),
    check: libTests({}, "tests/exports.test.ts"),
    needs: [],
    checkSeconds: 12,
  },
  {
    name: "catalog",
    summary:
      "the preset and block catalogs, hint codes, name registry and block tables",
    kind: "generated",
    inputs: [
      `${LIB}/src/blocks/**`,
      `${LIB}/src/sql/**`,
      `${LIB}/src/preset/**`,
      `${LIB}/package.json`,
      `${LIB}/api/exports.json`,
      "apps/docs/content/docs/(blocks)/blocks/**",
      "packages/registry/registry.json",
      "scripts/build-catalog.ts",
      "scripts/block-hints.ts",
      "scripts/entity-matrix.ts",
      "scripts/adoptable-tables.ts",
    ],
    // The catalog renders SQL without the api schema, the only reader of the list.
    excludes: [
      `${LIB}/src/sql/client-functions.generated.ts`,
      `${LIB}/src/sql/block-function-args.generated.ts`,
    ],
    outputs: [
      `${LIB}/src/preset/catalog.generated.ts`,
      `${LIB}/src/preset/block-catalog.generated.ts`,
      `${LIB}/src/blocks/name-registry.generated.ts`,
      `${LIB}/src/blocks/hint-codes.generated.ts`,
      `${LIB}/src/blocks/messages/hint-messages.generated.ts`,
      "docs/agents/entity-matrix.md",
      "apps/docs/content/docs/(blocks)/blocks/(using)/own-schemas.mdx",
      "apps/docs/content/docs/(blocks)/blocks/index.mdx",
      "apps/docs/content/docs/(blocks)/blocks/(automation)/automations.mdx",
    ],
    write: pnpm("catalog"),
    check: pnpm("catalog:check"),
    needs: [],
    checkSeconds: 66,
  },
  {
    name: "event-catalog",
    summary: "the JSON Schema of every event the blocks record",
    kind: "generated",
    inputs: [
      `${LIB}/src/blocks/**`,
      `${LIB}/src/core/block-events.ts`,
      `${LIB}/src/sql/modules/**`,
      `${LIB}/src/event-catalog/**`,
      `${LIB}/scripts/gen-event-catalog.ts`,
    ],
    excludes: [`${LIB}/src/event-catalog/catalog.generated.ts`],
    outputs: [
      `${LIB}/src/event-catalog/catalog.generated.ts`,
      `${LIB}/schemas/events.json`,
    ],
    write: lib("gen:event-catalog"),
    check: lib("gen:event-catalog", "--check"),
    needs: [],
    checkSeconds: 6,
  },
  {
    name: "client-functions",
    summary: "the module functions each TypeScript client calls",
    kind: "generated",
    inputs: [
      `${LIB}/src/blocks/**`,
      `${LIB}/src/sql/**`,
      "scripts/build-client-functions.ts",
    ],
    outputs: [
      `${LIB}/src/sql/client-functions.generated.ts`,
      `${LIB}/src/sql/block-function-args.generated.ts`,
    ],
    write: pnpm("client-functions"),
    check: pnpm("client-functions:check"),
    needs: [],
    checkSeconds: 14,
  },
  {
    name: "error-codes",
    summary: "the codes the SQL modules raise",
    kind: "generated",
    inputs: [
      `${LIB}/src/sql/**`,
      `${LIB}/src/cli/error-codes.ts`,
      "scripts/build-error-codes.ts",
    ],
    outputs: [
      `${LIB}/src/cli/error-codes.generated.ts`,
      `${LIB}/schemas/error-codes.json`,
    ],
    write: pnpm("error-codes"),
    check: pnpm("error-codes:check"),
    needs: [],
    checkSeconds: 0.2,
  },
  {
    name: "skill-references",
    summary: "the block references of the consumer skill",
    kind: "generated",
    inputs: [
      `${LIB}/src/preset/**`,
      `${LIB}/api/naming.json`,
      "scripts/build-skill-references.ts",
    ],
    outputs: [
      `${LIB}/skills/better-supabase/references/catalog-*.md`,
      `${LIB}/skills/better-supabase/references/blocks.md`,
    ],
    write: pnpm("skill-references"),
    check: pnpm("skill-references:check"),
    needs: [],
    checkSeconds: 0.2,
  },
  {
    name: "config-schema",
    summary: "the JSON Schemas of the config and the design",
    kind: "generated",
    inputs: [
      `${LIB}/src/config/**`,
      `${LIB}/src/cli/config-schema.ts`,
      `${LIB}/src/blocks/*/manifest.ts`,
      `${LIB}/src/design/**`,
      `${LIB}/tests/config/config-json-schema.ts`,
      `${LIB}/tests/config/design-json-schema.ts`,
      `${LIB}/tests/config/config-annotations.ts`,
    ],
    outputs: [`${LIB}/schemas/config.json`, `${LIB}/schemas/design.json`],
    write: lib("gen:config-schema"),
    check: libTests(
      {},
      "tests/config/config-json-schema.test.ts",
      "tests/config/design-json-schema.test.ts",
    ),
    needs: [],
    checkSeconds: 4.3,
  },
  {
    name: "cli-data",
    summary: "the JSON Schema of each CLI command's data",
    kind: "generated",
    inputs: [
      `${LIB}/src/cli/results/**`,
      `${LIB}/src/cli/core/data-schemas.ts`,
      `${LIB}/tests/cli/data-schemas.ts`,
    ],
    outputs: [`${LIB}/schemas/cli-data/**`],
    write: lib("gen:cli-data"),
    check: libTests({}, "tests/cli/data-schemas.test.ts"),
    needs: [],
    checkSeconds: 2,
  },
  {
    name: "golden-sql",
    summary: "the rendered SQL of every module",
    kind: "generated",
    inputs: [
      `${LIB}/src/sql/**`,
      `${LIB}/tests/sql/render-golden-suite.ts`,
      ...GOLDEN_TESTS.map((file) => `${LIB}/${file}`),
    ],
    outputs: [`${LIB}/tests/sql/__golden__/**`],
    write: libTests({}, ...GOLDEN_TESTS, "--update"),
    check: libTests({}, ...GOLDEN_TESTS),
    needs: [],
    checkSeconds: 95,
  },
  {
    name: "init-fixture",
    summary: "the files `init` writes for Next.js",
    kind: "generated",
    inputs: [`${LIB}/src/cli/templates.ts`, `${LIB}/src/cli/templates/**`],
    outputs: ["tests/init-fixture/nextjs/**"],
    write: libTests(
      { INIT_FIXTURE_UPDATE: "1" },
      "tests/cli/init-fixture.test.ts",
    ),
    check: libTests({}, "tests/cli/init-fixture.test.ts"),
    needs: [],
    checkSeconds: 5.4,
  },
  ...(
    [
      ["declarative", 6],
      ["lienlink", 3],
      ["large-app", 7.5],
    ] as const
  ).map(([project, checkSeconds]): Artifact => ({
    name: `validation-${project}-sql`,
    summary: `the block SQL of the ${project} validation project`,
    kind: "generated",
    inputs: [
      `${LIB}/src/sql/**`,
      `tests/validation-${project}/better-supabase.config.ts`,
    ],
    outputs: [
      `tests/validation-${project}/supabase/schemas/**/900_better_supabase_*`,
      `tests/validation-${project}/supabase/better-supabase-data/**`,
    ],
    write: cli(`tests/validation-${project}`, "upgrade"),
    check: cli(`tests/validation-${project}`, "upgrade", "--check"),
    needs: [],
    checkSeconds,
  })),
  {
    name: "fixture-sql",
    summary:
      "the block SQL files of the fixture database, from the Next.js example",
    kind: "generated",
    inputs: [
      `${LIB}/src/sql/**`,
      "apps/examples/nextjs/better-supabase.config.ts",
    ],
    outputs: [
      "supabase/schemas/_better_supabase/**",
      "supabase/better-supabase-data/**",
    ],
    write: cli("apps/examples/nextjs", "upgrade"),
    check: cli("apps/examples/nextjs", "upgrade", "--check"),
    needs: [],
    checkSeconds: 52,
  },
  {
    name: "snapshot",
    summary: "the fixture database's schema snapshot",
    kind: "generated",
    inputs: ["supabase/migrations/**", "supabase/schemas/**"],
    outputs: ["supabase/snapshot.json"],
    write: cli(".", "gen", "--save-snapshot", "--cwd", "."),
    check: cli(".", "gen", "--save-snapshot", "--check", "--cwd", "."),
    needs: ["database"],
  },
  {
    name: "fixtures",
    summary: "the library's runtime test fixtures",
    kind: "generated",
    inputs: [
      "supabase/snapshot.json",
      `${LIB}/src/cli/gen/**`,
      `${LIB}/src/generators/**`,
      `${LIB}/tests/cli/fixtures/render.ts`,
      `${LIB}/tests/cli/fixtures/library.ts`,
    ],
    outputs: [
      `${LIB}/tests/fixtures/database.types.ts`,
      `${LIB}/tests/fixtures/generated*.ts`,
      `${LIB}/tests/fixtures/generated*.js`,
      `${LIB}/tests/fixtures/generated*.json`,
      `${LIB}/tests/fixtures/contract.*`,
    ],
    write: lib("gen:fixtures"),
    check: lib("gen:check"),
    needs: [],
    checkSeconds: 10,
  },
  {
    name: "clients",
    summary:
      "the typed clients of the examples, the type matrix and the validation projects",
    kind: "generated",
    inputs: [
      "supabase/snapshot.json",
      `${LIB}/src/cli/gen/**`,
      `${LIB}/src/generators/**`,
      "apps/examples/**/better-supabase.config.*",
      "tests/validation-*/better-supabase.config.*",
      "tests/types/*/better-supabase.config.*",
    ],
    outputs: [
      "apps/examples/**/lib/supabase/*generated*",
      "apps/examples/**/lib/supabase/contract.*",
      "apps/examples/**/lib/supabase/database.types.ts",
      "apps/examples/**/lib/supabase/proxy-permissions.generated.ts",
      "apps/examples/monorepo/runtime/src/*generated*",
      "apps/examples/monorepo/runtime/src/contract.*",
      "apps/examples/monorepo/runtime/src/database.types.ts",
      "tests/validation-*/src/*generated*",
      "tests/validation-*/src/contract.*",
      "tests/validation-*/src/database.types.ts",
      "tests/validation-*/src/runtime/*generated*",
      "tests/validation-*/src/runtime/contract.*",
      "tests/validation-*/src/runtime/database.types.ts",
      "tests/types/**/*generated*",
      "tests/types/**/contract.*",
      "tests/types/**/database.types.ts",
      "packages/registry/stubs/lib/supabase/blocks.generated.ts",
    ],
    write: pnpm("db:gen"),
    check: pnpm("gen:check"),
    needs: ["build"],
    checkSeconds: 98,
  },
  {
    name: "recipes",
    summary: "the UI recipe pages and skill references",
    kind: "generated",
    inputs: [
      "apps/examples/nextjs/src/**",
      "apps/examples/expo-powersync/src/**",
      "scripts/recipes/**",
      "scripts/build-recipes.ts",
    ],
    outputs: [
      "apps/docs/content/docs/(blocks)/registry/ui-recipes/**",
      `${LIB}/skills/better-supabase/references/ui-recipes.md`,
      `${LIB}/skills/better-supabase/references/ui-recipes/**`,
    ],
    write: pnpm("recipes"),
    check: pnpm("recipes:check"),
    needs: [],
    checkSeconds: 2.3,
  },
  {
    name: "adr-index",
    summary: "the index of the decision records",
    kind: "generated",
    inputs: [
      "docs/decisions/*.md",
      "docs/decisions/archive/*.md",
      "scripts/adr-index.ts",
      "scripts/build-adr-index.ts",
    ],
    outputs: ["docs/decisions/README.md"],
    write: pnpm("adrs"),
    check: pnpm("check:adrs"),
    needs: [],
    checkSeconds: 0.2,
  },
  {
    name: "page-slugs",
    summary: "the docs page slugs the docs proxy reads",
    kind: "generated",
    inputs: [
      "apps/docs/content/docs/**",
      "apps/docs/lib/page-slugs.ts",
      "apps/docs/scripts/page-slugs.ts",
    ],
    outputs: ["apps/docs/lib/page-slugs.json"],
    write: { run: ["node", "scripts/page-slugs.ts"], cwd: "apps/docs" },
    check: {
      run: ["node", "scripts/page-slugs.ts", "--check"],
      cwd: "apps/docs",
    },
    needs: [],
    checkSeconds: 0.2,
  },
  {
    name: "presets-wiring",
    summary: "the generated wiring of every named preset",
    kind: "generated",
    inputs: [`${LIB}/src/preset/**`, `${LIB}/src/cli/gen/**`],
    outputs: ["tests/validation-presets/src/wiring/**"],
    write: {
      run: [
        "pnpm",
        "--filter",
        "@better-supabase/validation-presets",
        "exec",
        "vitest",
        "run",
        "src/presets.test.ts",
      ],
      env: { UPDATE_WIRING: "1" },
    },
    check: {
      run: [
        "pnpm",
        "--filter",
        "@better-supabase/validation-presets",
        "exec",
        "vitest",
        "run",
        "src/presets.test.ts",
      ],
    },
    needs: ["build"],
    checkSeconds: 52,
  },
  {
    name: "practices",
    summary: "the per-module counts of the SQL practices ratchet",
    kind: "baseline",
    inputs: [`${LIB}/src/sql/**`],
    outputs: [`${LIB}/tests/sql/practices-baseline.json`],
    write: libTests({ UPDATE_PRACTICES: "1" }, ...PRACTICES_TESTS),
    check: libTests({}, ...PRACTICES_TESTS),
    needs: [],
    checkSeconds: 46,
  },
  {
    name: "test-budget",
    summary: "the library's test count budget",
    kind: "baseline",
    inputs: [`${LIB}/tests/**/*.test.ts`, `${LIB}/tests/**/*.test-d.ts`],
    outputs: ["scripts/test-budget.json"],
    write: pnpm("check:test-budget", "--update"),
    check: pnpm("check:test-budget"),
    needs: [],
    checkSeconds: 0.1,
  },
  {
    name: "suppressions",
    summary: "the suppression budget ratchet for library and script sources",
    kind: "baseline",
    inputs: [`${LIB}/src/**`, "scripts/*.ts"],
    excludes: [
      `${LIB}/src/**/*.generated.ts`,
      "scripts/*.test.ts",
      "scripts/check-suppression-budget.ts",
    ],
    outputs: ["scripts/suppression-budget.json"],
    write: pnpm("suppressions:update"),
    check: pnpm("suppressions:check"),
    needs: [],
    checkSeconds: 0.4,
  },
  {
    name: "bundle",
    summary: "the gzip size of every entry and consumer",
    kind: "baseline",
    inputs: [`${LIB}/src/**`, `${LIB}/tsdown.config.ts`, `${LIB}/package.json`],
    outputs: [
      "tests/bundle/baseline.json",
      "tests/bundle/baseline-shipped.json",
    ],
    write: script("@better-supabase/bundle", "update"),
    check: pnpm("size"),
    needs: ["build"],
  },
  {
    name: "next-build",
    summary: "the Next.js example's route sizes",
    kind: "baseline",
    inputs: ["apps/examples/nextjs/**", `${LIB}/src/**`],
    outputs: ["tests/next-build/*baseline.json"],
    write: script("@better-supabase/next-build", "update"),
    check: script("@better-supabase/next-build", "test"),
    needs: ["ci"],
    ciArtifact: "next-build-baselines",
  },
  {
    name: "types-perf",
    summary: "type instantiation counts and generator times",
    kind: "baseline",
    inputs: [`${LIB}/src/**`, "tests/types/perf/**"],
    outputs: ["tests/types/perf/baseline.json"],
    write: script("@better-supabase/types-perf", "update"),
    check: pnpm("typecheck:perf"),
    needs: ["ci"],
  },
  {
    name: "unit-time-budget",
    summary: "the unit test time budget and the coverage shard packing",
    kind: "baseline",
    inputs: [`${LIB}/tests/**/*.test.ts`],
    outputs: ["scripts/unit-time-budget.json"],
    write: { run: ["node", "scripts/unit-durations.ts", "--write"] },
    check: { run: ["node", "scripts/unit-durations.ts", "--check"] },
    needs: ["ci"],
  },
  {
    name: "block-map",
    summary: "each block's sources, tests, docs page and examples",
    kind: "generated",
    inputs: [
      `${LIB}/src/blocks/**`,
      `${LIB}/src/sql/**`,
      `${LIB}/tests/**/*.test.{ts,tsx}`,
      `${LIB}/tests/sql/__golden__/*.sql`,
      "supabase/tests/database/**",
      "supabase/schemas/_better_supabase/**",
      "apps/docs/content/docs/(blocks)/blocks/**",
      "apps/examples/**",
      `${LIB}/src/preset/block-catalog.generated.ts`,
      "scripts/build-block-map.ts",
      "scripts/block-map-data.ts",
    ],
    outputs: ["docs/agents/block-map.generated.json"],
    write: pnpm("block-map"),
    check: pnpm("block-map:check"),
    needs: [],
    checkSeconds: 4,
  },
];

/**
 * Files a person keeps whose names look generated: the test fixtures written
 * once with `gen --save-snapshot` against a scratch schema, and the JSON
 * Schemas of a contract and a snapshot, which have the names of the files they
 * describe. `artifact-registry.test.ts` fails when one is gone, so the list
 * stays true.
 */
export const HAND_KEPT_FILES: readonly string[] = [
  `${LIB}/schemas/contract.json`,
  `${LIB}/schemas/snapshot.json`,
  `${LIB}/tests/cli/fixtures/module-snapshot.json`,
  "tests/validation-crm/snapshot.json",
  "tests/validation-declarative/snapshot.json",
  "tests/validation-jsonc/snapshot.json",
  "tests/validation-lienlink/snapshot.json",
  "tests/validation-migrations/app/snapshot.json",
  "tests/validation-new-app/src/empty-snapshot.json",
  "tests/validation-single-tenant/snapshot.json",
];

/** The part of a glob before its first wildcard, which every match starts with. */
const literalPrefix = (glob: string): string => {
  const wildcard = glob.search(/[*?[{!]/);

  return wildcard === -1 ? glob : glob.slice(0, wildcard);
};

/**
 * `matchesGlob` behind a prefix test. The prefix settles most pairs, and the
 * guard test asks this about every tracked file and every glob.
 */
export const matchesPattern = (file: string, glob: string): boolean =>
  file.startsWith(literalPrefix(glob)) && matchesGlob(file, glob);

const matchesAny = (file: string, globs: readonly string[]): boolean =>
  globs.some((glob) => matchesPattern(file, glob));

export const isOutputOf = (artifact: Artifact, file: string): boolean =>
  matchesAny(file, artifact.outputs);

/** A file is an input only when it is not also an output of the entry. */
export const isInputOf = (artifact: Artifact, file: string): boolean =>
  !isOutputOf(artifact, file) &&
  !matchesAny(file, artifact.excludes ?? []) &&
  matchesAny(file, artifact.inputs);

export const artifactNamed = (name: string): Artifact | undefined =>
  ARTIFACTS.find((artifact) => artifact.name === name);

/**
 * The entries `files` can make stale, plus the entries that read their outputs,
 * in registry order.
 */
export const reachedBy = (files: readonly string[]): Artifact[] => {
  const reached = new Set<string>();

  for (const artifact of ARTIFACTS) {
    const upstreamOutputs = ARTIFACTS.filter((other) =>
      reached.has(other.name),
    ).flatMap((other) => other.outputs);

    if (
      files.some(
        (file) => isInputOf(artifact, file) || isOutputOf(artifact, file),
      ) ||
      upstreamOutputs.some((output) =>
        artifact.inputs.some(
          (input) => matchesGlob(output, input) || matchesGlob(input, output),
        ),
      )
    ) {
      reached.add(artifact.name);
    }
  }

  return ARTIFACTS.filter((artifact) => reached.has(artifact.name));
};

/** The command as one line, for messages. */
export const commandLine = (command: Command): string => {
  const line = [
    ...Object.entries(command.env ?? {}).map(
      ([key, value]) => `${key}=${value}`,
    ),
    ...command.run,
  ].join(" ");

  return command.cwd === undefined || command.cwd === "."
    ? line
    : `(cd ${command.cwd} && ${line})`;
};
