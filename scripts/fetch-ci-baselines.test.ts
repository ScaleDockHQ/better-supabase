import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { ARTIFACTS } from "./artifact-registry.ts";
import {
  CI_ARTIFACTS,
  movedNumbers,
  pickRun,
  WORKFLOW,
} from "./fetch-ci-baselines.ts";

const ROOT = join(import.meta.dirname, "..");
const SHA = "0123456789abcdef";

const run = (databaseId: number, status: string, createdAt: string) => ({
  databaseId,
  status,
  conclusion: status === "completed" ? "failure" : "",
  createdAt,
});

describe("pickRun", () => {
  it("takes the newest finished run, failed or not", () => {
    expect(
      pickRun(
        [
          run(1, "completed", "2026-12-15T10:00:00Z"),
          run(2, "completed", "2026-12-15T11:00:00Z"),
          run(3, "in_progress", "2026-12-15T12:00:00Z"),
        ],
        SHA,
      ),
    ).toEqual({ run: run(2, "completed", "2026-12-15T11:00:00Z") });
  });

  it("names the command to wait with while CI runs", () => {
    expect(
      pickRun([run(3, "in_progress", "2026-12-15T12:00:00Z")], SHA),
    ).toEqual({ stop: expect.stringContaining("pnpm ci:wait"), code: 3 });
  });

  it("tells the agent to push when no run exists", () => {
    expect(pickRun([], SHA)).toEqual({
      stop: expect.stringContaining("Commit and push"),
      code: 3,
    });
  });
});

describe("movedNumbers", () => {
  it("lists only the numbers that changed", () => {
    expect(
      movedNumbers(
        { "/a": { raw: 10 }, "/b": { raw: 5 } },
        { "/a": { raw: 12 }, "/b": { raw: 5 }, "/c": { raw: 1 } },
      ),
    ).toEqual(["/a raw: 10 to 12", "/c: new"]);
  });
});

describe("the CI baseline artifacts", () => {
  it("are uploaded by name in verify.yml", () => {
    const workflow = readFileSync(
      join(ROOT, ".github/workflows/verify.yml"),
      "utf-8",
    );

    for (const name of Object.keys(CI_ARTIFACTS)) {
      expect(workflow).toMatch(new RegExp(`name: ${name}\\b`));
    }
  });

  it("are the ones the registry names", () => {
    const named = ARTIFACTS.flatMap((artifact) =>
      artifact.ciArtifact === undefined ? [] : [artifact.ciArtifact],
    );

    expect(named.toSorted()).toEqual(Object.keys(CI_ARTIFACTS).toSorted());
  });

  it("are read from the workflow that calls verify.yml", () => {
    expect(
      readFileSync(join(ROOT, ".github/workflows/ci.yml"), "utf-8"),
    ).toContain("verify.yml");
    expect(WORKFLOW).toBe("ci.yml");
  });
});
