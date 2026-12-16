// `pnpm regen`: rewrites the committed generated files of
// scripts/artifact-registry.ts in registry order.
//
//   pnpm regen            the generated entries your change can have made stale
//                         (files changed against origin/main plus the working tree)
//   pnpm regen <name>...  those entries, baselines included
//   pnpm regen --all      every generated entry
//   pnpm regen --list     the registry
//
// An entry with a CI artifact (`next-build`) downloads the numbers CI measured on HEAD, because
// a local measurement of it is a guess (scripts/fetch-ci-baselines.ts).
//
// A baseline records a measurement or a ratchet, so only its name rewrites it:
// the other forms name the baselines they leave.
import { spawnSync } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import { createConnection } from "node:net";
import { join } from "node:path";
import { argv, exit } from "node:process";

import type { Artifact, Command } from "./artifact-registry.ts";

import {
  ARTIFACTS,
  artifactNamed,
  commandLine,
  reachedBy,
} from "./artifact-registry.ts";
import { changedFiles } from "./check-changed.ts";

const ROOT = join(import.meta.dirname, "..");
const ENV_FILE = join(ROOT, ".env.development.local");

/**
 * The variables of `.env.development.local`, where `supabase:start` writes the
 * stack's URLs.
 */
export const readEnvFile = (text: string): Record<string, string> =>
  Object.fromEntries(
    text
      .split("\n")
      .map((line) => /^\s*([A-Z0-9_]+)\s*=\s*"?([^"]*)"?\s*$/.exec(line))
      .filter((match) => match !== null)
      .map((match) => [match[1] ?? "", match[2] ?? ""]),
  );

export const stackEnv = (): Record<string, string> =>
  existsSync(ENV_FILE) ? readEnvFile(readFileSync(ENV_FILE, "utf-8")) : {};

/** Whether the local stack's database accepts a connection within a second. */
export const databaseUp = async (url: string | undefined): Promise<boolean> => {
  if (url === undefined) {
    return false;
  }

  const { hostname, port } = new URL(url);

  return new Promise((done) => {
    const socket = createConnection({
      host: hostname,
      port: Number(port || "5432"),
    });

    const finish = (up: boolean): void => {
      socket.destroy();
      done(up);
    };

    socket.setTimeout(1000, () => {
      finish(false);
    });
    socket.once("connect", () => {
      finish(true);
    });
    socket.once("error", () => {
      finish(false);
    });
  });
};

const execute = (command: Command, env: Record<string, string>): boolean => {
  const [program, ...args] = command.run;

  const result = spawnSync(program, args, {
    cwd: join(ROOT, command.cwd ?? "."),
    stdio: "inherit",
    env: { ...process.env, ...env, ...command.env },
  });

  return result.status === 0;
};

const pad = (text: string, width: number): string => text.padEnd(width);

export const listing = (): string => {
  const rows = ARTIFACTS.map((artifact) => [
    artifact.name,
    artifact.kind,
    artifact.needs.join(",") || "-",
    artifact.checkSeconds === undefined
      ? "-"
      : `${String(artifact.checkSeconds)} s`,
    commandLine(artifact.write),
  ]);

  const header = ["name", "kind", "needs", "check", "write"];

  const widths = header.map((title, column) =>
    Math.max(title.length, ...rows.map((row) => (row[column] ?? "").length)),
  );

  return [header, ...rows]
    .map((row) =>
      row
        .map((cell, column) =>
          column === row.length - 1 ? cell : pad(cell, widths[column] ?? 0),
        )
        .join("  "),
    )
    .join("\n");
};

const leaveBaselines = (
  artifacts: readonly Artifact[],
  why: string,
): Artifact[] => {
  for (const artifact of artifacts.filter(
    (entry) => entry.kind === "baseline",
  )) {
    console.log(
      `regen: leave baseline ${artifact.name}: ${why}; run \`pnpm regen ${artifact.name}\` to rewrite it.`,
    );
  }

  return artifacts.filter((artifact) => artifact.kind === "generated");
};

const select = (args: readonly string[]): Artifact[] => {
  if (args.includes("--all")) {
    return leaveBaselines(ARTIFACTS, "it records a measurement or a ratchet");
  }

  const names = args.filter((arg) => !arg.startsWith("--"));

  if (names.length > 0) {
    const unknown = names.filter((name) => artifactNamed(name) === undefined);

    if (unknown.length > 0) {
      console.error(
        `regen: no entry named ${unknown.join(", ")}. \`pnpm regen --list\` prints them.`,
      );
      exit(1);
    }

    return ARTIFACTS.filter((artifact) => names.includes(artifact.name));
  }

  return leaveBaselines(
    reachedBy(changedFiles()),
    "it may move with this change, so review it first",
  );
};

const main = async (): Promise<void> => {
  const args = argv.slice(2);

  if (args.includes("--list")) {
    console.log(listing());

    return;
  }

  const selected = select(args);

  if (selected.length === 0) {
    console.log("regen: no generated file depends on the changed files.");

    return;
  }

  const env = stackEnv();
  const up = await databaseUp(env["SUPABASE_DB_URL"]);
  const failed: string[] = [];
  const skipped: string[] = [];
  let built = false;

  for (const artifact of selected) {
    if (artifact.ciArtifact !== undefined) {
      console.log(
        `regen: ${artifact.name}: download the numbers CI measured (${artifact.ciArtifact})`,
      );

      if (
        !execute(
          {
            run: ["node", "scripts/fetch-ci-baselines.ts", artifact.ciArtifact],
          },
          {},
        )
      ) {
        failed.push(artifact.name);
      }

      continue;
    }

    if (artifact.needs.includes("ci")) {
      console.log(
        `regen: skip ${artifact.name}: its numbers are measured on the CI machine; CI checks it with \`${commandLine(artifact.check)}\`, and \`${commandLine(artifact.write)}\` writes local numbers when asked.`,
      );
      continue;
    }

    if (artifact.needs.includes("database") && !up) {
      console.log(
        `regen: skip ${artifact.name}: it needs the local database, which is not running. Run \`pnpm supabase:start\`, then \`pnpm regen ${artifact.name}\`.`,
      );
      skipped.push(artifact.name);
      continue;
    }

    if (artifact.needs.includes("build") && !built) {
      console.log("regen: build better-supabase (a cache hit when unchanged)");

      if (
        !execute(
          {
            run: [
              "node_modules/.bin/turbo",
              "run",
              "build",
              "--filter=better-supabase",
              "--output-logs=errors-only",
            ],
          },
          {},
        )
      ) {
        failed.push("build");
        break;
      }

      built = true;
    }

    console.log(`regen: ${artifact.name}: ${commandLine(artifact.write)}`);

    if (
      !execute(artifact.write, artifact.needs.includes("database") ? env : {})
    ) {
      failed.push(artifact.name);
    }
  }

  const done = selected.length - failed.length - skipped.length;

  const failures = failed.length > 0 ? `; failed: ${failed.join(", ")}` : "";

  const skips =
    skipped.length > 0 ? `; not regenerated: ${skipped.join(", ")}` : "";

  console.log(
    `regen: ${String(done)} of ${String(selected.length)} entries ran${failures}${skips}`,
  );

  if (failed.length > 0) {
    exit(1);
  }

  if (skipped.length > 0) {
    exit(3);
  }
};

if (import.meta.main) {
  await main();
}
