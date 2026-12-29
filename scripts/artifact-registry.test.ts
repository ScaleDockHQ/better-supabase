import { execFileSync } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { join, posix } from "node:path";
import { describe, expect, it } from "vitest";

import type { Command } from "./artifact-registry.ts";

import {
  ARTIFACTS,
  HAND_KEPT_SNAPSHOTS,
  isInputOf,
  isOutputOf,
  matchesPattern,
  reachedBy,
} from "./artifact-registry.ts";
import { artifactSteps, GENERATED } from "./check-changed.ts";

const ROOT = join(import.meta.dirname, "..");

// The repo's file list outgrows execFileSync's 1 MiB default output buffer.
const tracked = execFileSync(
  "git",
  ["ls-files", "--cached", "--others", "--exclude-standard"],
  { cwd: ROOT, encoding: "utf-8", maxBuffer: 64 * 1024 * 1024 },
)
  .split("\n")
  .filter((file) => file.length > 0 && existsSync(join(ROOT, file)));

const scriptsOf = (dir: string): Record<string, string> => {
  // SAFETY: a package.json; only `scripts` is read.
  const manifest = JSON.parse(
    readFileSync(join(ROOT, dir, "package.json"), "utf-8"),
  ) as { scripts?: Record<string, string> };

  return manifest.scripts ?? {};
};

const ROOT_SCRIPTS = scriptsOf(".");

/** Workspace folders by package name. */
const WORKSPACES = new Map(
  tracked
    .filter((file) => file.endsWith("/package.json"))
    .map((file) => file.slice(0, -"/package.json".length))
    .map((dir): [string, string] => {
      // SAFETY: a package.json; only `name` is read.
      const { name } = JSON.parse(
        readFileSync(join(ROOT, dir, "package.json"), "utf-8"),
      ) as { name?: string };

      return [name ?? dir, dir];
    }),
);

const ownerOf = (file: string): string | undefined =>
  ARTIFACTS.find((artifact) => isOutputOf(artifact, file))?.name;

/** Why a command can't run as written, or undefined when it can. */
const brokenCommand = (command: Command): string | undefined => {
  const cwd = command.cwd ?? ".";
  const [program, ...args] = command.run;

  if (!existsSync(join(ROOT, cwd))) {
    return `${cwd} does not exist`;
  }

  if (program === "node") {
    const file = args[0] ?? "";

    return existsSync(join(ROOT, cwd, file)) ? undefined : `no file ${file}`;
  }

  if (program !== "pnpm") {
    return `unknown program ${program}`;
  }

  if (args[0] === "run") {
    return ROOT_SCRIPTS[args[1] ?? ""] === undefined
      ? `no root script ${args[1] ?? ""}`
      : undefined;
  }

  if (args[0] !== "--filter") {
    return `pnpm ${args[0] ?? ""}: name a root script with \`run\`, since pnpm runs its own command of the same name first`;
  }

  const dir = WORKSPACES.get(args[1] ?? "");

  if (dir === undefined) {
    return `no workspace ${args[1] ?? ""}`;
  }

  if (args[2] === "exec") {
    const missing = args
      .slice(3)
      .filter((arg) => /\.(?:test|spec)\.ts$/.test(arg))
      .filter((file) => !existsSync(join(ROOT, dir, file)));

    return missing.length > 0 ? `no test ${missing.join(", ")}` : undefined;
  }

  if (args[2] !== "run") {
    return `pnpm --filter ${args[1] ?? ""} ${args[2] ?? ""}: name a script with \`run\`, since pnpm runs its own command of the same name first`;
  }

  return scriptsOf(dir)[args[3] ?? ""] === undefined
    ? `no script ${args[3] ?? ""} in ${dir}`
    : undefined;
};

describe("the generated artifact registry", () => {
  it("has unique names", () => {
    const names = ARTIFACTS.map((artifact) => artifact.name);

    expect(new Set(names).size).toBe(names.length);
  });

  it("names only commands that exist", () => {
    const broken = ARTIFACTS.flatMap((artifact) =>
      [artifact.write, artifact.check].flatMap((command) => {
        const reason = brokenCommand(command);

        return reason === undefined ? [] : [`${artifact.name}: ${reason}`];
      }),
    );

    expect(broken).toEqual([]);
  });

  it("has an entry for every *:check script in the verify line", () => {
    const verify = ROOT_SCRIPTS["verify"] ?? "";

    // The formatter checks style, not a generated file.
    const checks = (verify.match(/\S+:check\b/g) ?? []).filter(
      (task) => task !== "format:check",
    );

    const covered = new Set(
      ARTIFACTS.flatMap((artifact) =>
        artifact.check.run[1] === "run" ? [artifact.check.run[2]] : [],
      ),
    );

    expect(checks.length).toBeGreaterThan(4);
    expect(checks.filter((task) => !covered.has(task))).toEqual([]);
  });

  it("owns every generated file", () => {
    const orphans = tracked.filter(
      (file) =>
        (GENERATED.test(file) || file.includes(".generated.")) &&
        !HAND_KEPT_SNAPSHOTS.includes(file) &&
        ownerOf(file) === undefined,
    );

    expect(orphans).toEqual([]);
  });

  it("owns every file whose header says a script generates it", () => {
    const orphans = tracked
      .filter((file) => /\.(?:ts|js|json|md|mdx|sql)$/.test(file))
      .filter((file) => !file.includes("/node_modules/"))
      .filter((file) => {
        if (ownerOf(file) !== undefined || HAND_KEPT_SNAPSHOTS.includes(file)) {
          return false;
        }

        const head = readFileSync(join(ROOT, file), "utf-8").slice(0, 300);

        return /Generated by scripts\/|Do not edit; run `pnpm/.test(head);
      });

    expect(orphans).toEqual([]);
  });

  it("gives every generated file one writer", () => {
    const shared = tracked.filter(
      (file) =>
        ARTIFACTS.filter((artifact) => isOutputOf(artifact, file)).length > 1,
    );

    expect(shared).toEqual([]);
  });

  it("runs every test that writes a snapshot file an entry owns", () => {
    const written = tracked
      .filter((file) => file.endsWith(".test.ts"))
      .flatMap((file) =>
        [
          ...readFileSync(join(ROOT, file), "utf-8").matchAll(
            /\.toMatchFileSnapshot\(\s*["'`]([^"'`$]+)["'`]/g,
          ),
        ].map(([, path]) => ({
          file,
          snapshot: posix.join(posix.dirname(file), path ?? ""),
        })),
      );

    const missed = written.flatMap(({ file, snapshot }) => {
      const owner = ARTIFACTS.find((artifact) =>
        isOutputOf(artifact, snapshot),
      );

      return owner === undefined ||
        [owner.write, owner.check].every(({ run }) =>
          run.some(
            (arg) => arg.endsWith(".test.ts") && file.endsWith(`/${arg}`),
          ),
        )
        ? []
        : [`${owner.name} does not run ${file}, which writes ${snapshot}`];
    });

    expect(written.length).toBeGreaterThan(10);
    expect(missed).toEqual([]);
  });

  it("lists only hand-kept snapshots that exist", () => {
    expect(
      HAND_KEPT_SNAPSHOTS.filter((file) => !tracked.includes(file)),
    ).toEqual([]);
  });

  it("matches a committed file with every output glob", () => {
    const empty = ARTIFACTS.flatMap((artifact) =>
      artifact.outputs
        .filter((glob) => !tracked.some((file) => matchesPattern(file, glob)))
        .map((glob) => `${artifact.name}: ${glob}`),
    );

    expect(empty).toEqual([]);
  });

  it("runs an entry after every entry whose outputs it reads", () => {
    const outputs = new Map(
      ARTIFACTS.map((artifact) => [
        artifact.name,
        tracked.filter((file) => isOutputOf(artifact, file)),
      ]),
    );

    const late = ARTIFACTS.flatMap((artifact, index) =>
      ARTIFACTS.slice(index + 1)
        .filter((later) =>
          (outputs.get(later.name) ?? []).some((file) =>
            isInputOf(artifact, file),
          ),
        )
        .map((later) => `${artifact.name} reads ${later.name}`),
    );

    expect(late).toEqual([]);
  });
});

describe("reachedBy", () => {
  it("follows an output into the entries that read it", () => {
    const names = reachedBy([
      "packages/better-supabase/src/preset/presets.ts",
    ]).map((artifact) => artifact.name);

    expect(names).toContain("catalog");
    expect(names).toContain("skill-references");
    expect(names).not.toContain("recipes");
  });

  it("reaches nothing for a file no generator reads", () => {
    expect(reachedBy(["packages/better-supabase/README.md"])).toEqual([]);
  });
});

describe("artifactSteps", () => {
  it("checks a hand-edited output even when its check is slow", () => {
    const { steps } = artifactSteps([
      "packages/better-supabase/src/preset/catalog.generated.ts",
    ]);

    const catalog = steps.find((step) => step.name === "fresh catalog");

    expect(catalog?.hint).toContain("pnpm regen catalog");
  });

  it("runs a cheap check for a changed input", () => {
    const { steps, notes } = artifactSteps([
      "packages/better-supabase/src/cli/error-codes.ts",
    ]);

    expect(steps.map((step) => step.name)).toEqual([
      "fresh error-codes",
      "fresh suppressions",
    ]);
    expect(notes).toEqual([]);
  });

  it("leaves a slow check to CI with a note naming the regen command", () => {
    const { steps, notes } = artifactSteps([
      "packages/better-supabase/src/preset/presets.ts",
    ]);

    expect(steps.map((step) => step.name)).not.toContain("fresh catalog");
    expect(notes.join("\n")).toContain("pnpm regen catalog");
  });

  it("plans nothing for a file no generator reads", () => {
    expect(artifactSteps(["packages/better-supabase/README.md"])).toEqual({
      steps: [],
      notes: [],
    });
  });

  it("checks the migration order when a migration changes", () => {
    const { steps } = artifactSteps([
      "supabase/migrations/20990101000000_x.sql",
    ]);

    expect(steps.map((step) => step.name)).toContain("migration order");
  });
});
