// Agent-facing check planner and runner.
//   pnpm agent:check --plan [paths...]        read-only plan (add --json for JSON)
//   pnpm agent:check [paths...]               runs the selected fast local checks
//
// Shows owning workspaces, relevant guides and examples, generated outputs from
// `scripts/artifact-registry.ts`, fast local checks, explicit prerequisites and
// deferred CI work. Unknown paths widen selection rather than guessing narrow.
import { spawnSync } from "node:child_process";
import { existsSync } from "node:fs";
import { join, relative, resolve } from "node:path";
import { argv, exit } from "node:process";

import { commandLine, reachedBy } from "./artifact-registry.ts";
import { blocksTouchedBy, readBlockMap } from "./block-map-data.ts";
import {
  artifactSteps,
  changedFiles,
  LOCAL_SELECTION_CAP,
  planSteps,
  workspaceOf,
} from "./check-changed.ts";
import { select } from "./select-tests.ts";

export interface Prerequisite {
  readonly name: string;
  readonly status: "missing" | "ready";
  readonly detail: string;
  readonly fix?: string;
}

export interface PlannedArtifact {
  readonly name: string;
  readonly kind: "baseline" | "generated";
  readonly summary: string;
  readonly write: string;
  readonly check: string;
  readonly needs: readonly string[];
}

export interface AgentPlan {
  readonly files: readonly string[];
  readonly workspaces: readonly string[];
  readonly guides: readonly string[];
  readonly examples: readonly string[];
  readonly artifacts: readonly PlannedArtifact[];
  readonly localChecks: readonly string[];
  readonly prerequisites: readonly Prerequisite[];
  readonly deferredCi: readonly string[];
  readonly widened: boolean;
  readonly widenReasons: readonly string[];
}

interface GuideRule {
  readonly match: RegExp;
  readonly guides: readonly string[];
  readonly examples?: readonly string[];
}

const GUIDE_RULES: readonly GuideRule[] = [
  {
    match: /^packages\/better-supabase\/src\/(?:sql|blocks)\//,
    guides: [
      "docs/agents/blocks.md",
      ".agents/rules/also-update-blocks.mdc",
      "docs/agents/database.md",
    ],
    examples: ["apps/examples/nextjs"],
  },
  {
    match: /^packages\/better-supabase\/src\/cli\//,
    guides: ["docs/agents/cli.md", ".agents/rules/also-update-library.mdc"],
    examples: ["tests/validation-new-app"],
  },
  {
    match: /^packages\/better-supabase\/src\/next\//,
    guides: ["docs/agents/nextjs.md", ".agents/rules/also-update-library.mdc"],
    examples: ["apps/examples/nextjs"],
  },
  {
    match: /^packages\/better-supabase\/src\/core\//,
    guides: ["docs/agents/core.md", ".agents/rules/also-update-library.mdc"],
  },
  {
    match:
      /^packages\/better-supabase\/src\/(?:hono|express|orpc|react|expo|svelte|vue|nuxt|solid|nestjs)\//,
    guides: [
      "docs/agents/adapters.md",
      ".agents/rules/also-update-library.mdc",
    ],
  },
  {
    match: /^packages\/better-supabase\/src\/eve\//,
    guides: ["docs/agents/eve.md"],
    examples: ["apps/examples/eve"],
  },
  {
    match:
      /^packages\/(?:mollie|moneybird|exact-online|visma-eaccounting|pipedrive)\//,
    guides: ["docs/agents/providers.md"],
  },
  {
    match: /^supabase\//,
    guides: ["docs/agents/database.md", ".agents/rules/also-update-blocks.mdc"],
  },
  {
    match: /^apps\/docs\//,
    guides: [".agents/rules/docs-content.mdc", ".agents/rules/reui.mdc"],
  },
  {
    match: /^apps\/examples\/nextjs\//,
    guides: [
      "docs/agents/nextjs.md",
      ".agents/rules/reui.mdc",
      ".agents/rules/local-dev-portless-agent-browser.mdc",
    ],
    examples: ["apps/examples/nextjs"],
  },
  {
    match: /^apps\//,
    guides: [
      ".agents/rules/reui.mdc",
      ".agents/rules/local-dev-portless-agent-browser.mdc",
    ],
  },
  {
    match:
      /^(?:scripts|\.github|package\.json|turbo\.json|pnpm-workspace\.yaml)/,
    guides: [
      "docs/agents/tooling.md",
      "docs/agents/commands.md",
      ".agents/rules/also-update-repo.mdc",
    ],
  },
  {
    match: /^(?:AGENTS\.md|docs\/agents\/|\.agents\/)/,
    guides: ["docs/agents/reference.md", "docs/agents/commands.md"],
  },
];

const KNOWN_ROOT =
  /^(?:packages|apps|tests|supabase|scripts|docs|\.agents|\.github)\/|^(?:AGENTS\.md|CLAUDE\.md|CONTRIBUTING\.md|README\.md|package\.json|pnpm-workspace\.yaml|pnpm-lock\.yaml|turbo\.json|tsconfig\.json|knip\.mts|oxlint\.config\.ts|oxfmt\.config\.ts|vitest\.config\.ts)$/;

const ROOT = join(import.meta.dirname, "..");

const uniqueSorted = (values: Iterable<string>): string[] =>
  [...new Set(values)].toSorted((a, b) => a.localeCompare(b));

export interface PrerequisiteProbe {
  readonly distBuilt: boolean;
  readonly localEnvExists: boolean;
  readonly rgAvailable: boolean;
}

function probePrerequisites(root: string): PrerequisiteProbe {
  const rg = spawnSync("rg", ["--version"], { encoding: "utf-8" });

  return {
    distBuilt: existsSync(join(root, "packages/better-supabase/dist")),
    localEnvExists: existsSync(join(root, ".env.development.local")),
    rgAvailable: rg.error === undefined && rg.status === 0,
  };
}

/** Builds a read-only agent plan for `files`. */
export function buildAgentPlan(
  files: readonly string[],
  root: string = ROOT,
  probe: PrerequisiteProbe = probePrerequisites(root),
): AgentPlan {
  const normalized = uniqueSorted(
    files
      .map((file) => file.replaceAll("\\", "/").replace(/^\.\//, ""))
      .filter((file) => file.length > 0),
  );

  const workspaces = uniqueSorted(
    normalized.map((file) => workspaceOf(file) || "(root)"),
  );

  const guideSet = new Set<string>(["AGENTS.md"]);
  const exampleSet = new Set<string>();
  const widenReasons: string[] = [];

  for (const file of normalized) {
    let matchedRule = false;

    for (const rule of GUIDE_RULES) {
      if (rule.match.test(file)) {
        matchedRule = true;

        for (const guide of rule.guides) {
          guideSet.add(guide);
        }

        for (const example of rule.examples ?? []) {
          exampleSet.add(example);
        }
      }
    }

    if (!KNOWN_ROOT.test(file)) {
      widenReasons.push(`unknown path "${file}" widens selection`);
    } else if (!matchedRule && file.startsWith("packages/better-supabase/")) {
      guideSet.add("docs/agents/reference.md");
    }
  }

  const blockMap = readBlockMap(root);

  const touchedBlocks =
    blockMap === undefined ? undefined : blocksTouchedBy(blockMap, normalized);

  if (touchedBlocks !== undefined) {
    for (const entry of touchedBlocks.entries) {
      if (entry.docs !== null) {
        guideSet.add(entry.docs);
      }

      for (const example of entry.examples) {
        exampleSet.add(example);
      }
    }
  }

  const reached = reachedBy(normalized);

  const artifacts: PlannedArtifact[] = reached.map((artifact) => ({
    name: artifact.name,
    kind: artifact.kind,
    summary: artifact.summary,
    write: `pnpm regen ${artifact.name}`,
    check: commandLine(artifact.check),
    needs: artifact.needs,
  }));

  const artifactPlan = artifactSteps(normalized);

  const existingFiles = normalized.filter((file) =>
    existsSync(join(root, file)),
  );

  const localStepList =
    existingFiles.length > 0
      ? [...planSteps(existingFiles), ...artifactPlan.steps]
      : [...artifactPlan.steps];

  const localChecks = localStepList.map((step) => step.name);

  const deferredCi: string[] = [...artifactPlan.notes];

  const selection =
    normalized.length > 0 ? select(normalized, root) : undefined;

  if (selection?.mode === "full") {
    widenReasons.push(...selection.reasons);
    deferredCi.push(
      `library unit suite widened to full (${selection.reasons.at(-1) ?? "unmapped path"}); CI runs all 18 coverage shards`,
    );
  } else if (
    selection !== undefined &&
    selection.tests.length > LOCAL_SELECTION_CAP
  ) {
    deferredCi.push(
      `CI runs ${String(selection.tests.length)} library unit tests (over local cap ${String(LOCAL_SELECTION_CAP)}) plus 18 coverage shards`,
    );
  }

  const needsStack =
    normalized.some(
      (file) =>
        file.startsWith("supabase/") ||
        file.startsWith("packages/better-supabase/src/sql/") ||
        file.endsWith(".integration.test.ts"),
    ) || reached.some((artifact) => artifact.needs.includes("database"));

  if (needsStack) {
    deferredCi.push(
      "local stack integration and pgTAP suites (`pnpm supabase:test`, `pnpm test:integration` or `pnpm block:prove --changed`)",
    );
  }

  if (widenReasons.length > 0) {
    deferredCi.push(
      "full static and workspace verification (`pnpm verify` in CI)",
    );
  }

  const needsBuild =
    workspaces.some(
      (workspace) =>
        workspace !== "(root)" && workspace !== "packages/better-supabase",
    ) || reached.some((artifact) => artifact.needs.includes("build"));

  const rgPrereq: Prerequisite = probe.rgAvailable
    ? {
        name: "ripgrep (rg)",
        status: "ready",
        detail: "available for importer scanning",
      }
    : {
        name: "ripgrep (rg)",
        status: "missing",
        detail: "required by `pnpm check` importer lookup",
        fix: "brew install ripgrep",
      };

  const prerequisites: Prerequisite[] = [rgPrereq];

  if (needsBuild) {
    prerequisites.push(
      probe.distBuilt
        ? {
            name: "built library dist",
            status: "ready",
            detail: "packages/better-supabase/dist is present",
          }
        : {
            name: "built library dist",
            status: "missing",
            detail:
              "consumers and dist-backed checks need packages/better-supabase/dist",
            fix: "pnpm build:packages",
          },
    );
  }

  if (needsStack) {
    prerequisites.push(
      probe.localEnvExists
        ? {
            name: "local Supabase stack",
            status: "ready",
            detail:
              ".env.development.local is present (verify stack is running before DB tests)",
          }
        : {
            name: "local Supabase stack",
            status: "missing",
            detail:
              ".env.development.local is missing; database checks and integration tests cannot run",
            fix: "pnpm supabase:start",
          },
    );
  }

  return {
    files: normalized,
    workspaces,
    guides: uniqueSorted(
      [...guideSet].filter((guide) => existsSync(join(root, guide))),
    ),
    examples: uniqueSorted(exampleSet),
    artifacts,
    localChecks,
    prerequisites,
    deferredCi: uniqueSorted(deferredCi),
    widened: widenReasons.length > 0,
    widenReasons: uniqueSorted(widenReasons),
  };
}

/** Formats an `AgentPlan` as readable plain text. */
export function formatPlan(plan: AgentPlan): string {
  const lines: string[] = [
    `Files (${String(plan.files.length)}):`,
    ...(plan.files.length > 0
      ? plan.files.map((file) => `  - ${file}`)
      : ["  (none)"]),
    `Workspaces: ${plan.workspaces.join(", ") || "(none)"}`,
    "Guides:",
    ...(plan.guides.length > 0
      ? plan.guides.map((guide) => `  - ${guide}`)
      : ["  (none)"]),
  ];

  if (plan.examples.length > 0) {
    lines.push(
      "Examples:",
      ...plan.examples.map((example) => `  - ${example}`),
    );
  }

  lines.push(
    "Generated outputs / baselines:",
    ...(plan.artifacts.length > 0
      ? plan.artifacts.map(
          (artifact) =>
            `  - ${artifact.name} (${artifact.kind}): ${artifact.write} | check: ${artifact.check}`,
        )
      : ["  (none)"]),
    "Fast local checks:",
    ...(plan.localChecks.length > 0
      ? plan.localChecks.map((check) => `  - ${check}`)
      : ["  (none)"]),
    "Prerequisites:",
    ...plan.prerequisites.map(
      (prereq) =>
        `  - [${prereq.status}] ${prereq.name}: ${prereq.detail}${prereq.fix === undefined ? "" : ` (run: ${prereq.fix})`}`,
    ),
    "Deferred CI work:",
    ...(plan.deferredCi.length > 0
      ? plan.deferredCi.map((item) => `  - ${item}`)
      : ["  (none beyond standard PR verify lanes)"]),
  );

  if (plan.widened) {
    lines.push(
      "Widened selection reasons:",
      ...plan.widenReasons.map((reason) => `  - ${reason}`),
    );
  }

  return lines.join("\n");
}

function main(): void {
  const args = argv.slice(2);
  const planOnly = args.includes("--plan");
  const asJson = args.includes("--json");
  const force = args.includes("--force");

  const given = args
    .filter((arg) => !arg.startsWith("--"))
    .map((file) => relative(ROOT, resolve(file)));

  const files = given.length > 0 ? given : changedFiles();

  if (planOnly) {
    const plan = buildAgentPlan(files, ROOT);
    console.log(asJson ? JSON.stringify(plan, null, 2) : formatPlan(plan));

    return;
  }

  const plan = buildAgentPlan(files, ROOT);

  const missing = plan.prerequisites.filter(
    (prereq) => prereq.status === "missing" && prereq.name === "ripgrep (rg)",
  );

  if (missing.length > 0) {
    for (const prereq of missing) {
      console.error(
        `Missing prerequisite ${prereq.name}: ${prereq.detail}${prereq.fix === undefined ? "" : ` (${prereq.fix})`}`,
      );
    }

    exit(2);
  }

  const runArgs = [
    "scripts/check-changed.ts",
    ...(force ? ["--force"] : []),
    ...files,
  ];

  const result = spawnSync("node", runArgs, { cwd: ROOT, stdio: "inherit" });
  exit(result.status ?? 1);
}

if (import.meta.main) {
  main();
}
