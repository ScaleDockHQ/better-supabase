import { existsSync } from "node:fs";
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import type { RunProcess } from "../../src/cli/exec.ts";
import type { ManagedStack, StackReport } from "../../src/cli/stacks.ts";

import { parseEnv } from "../../src/cli/env.ts";
import {
  branchName,
  emptyStackFolders,
  parseStackList,
  prunePlan,
  removeEmptyStackFolders,
  reportStacks,
  stacksFolder,
} from "../../src/cli/stacks.ts";

const LIST = JSON.stringify({
  stacks: [
    {
      id: "aaa",
      project_root: "/code/app",
      name: "app",
      branch_context: "refs/heads/main",
      runtime: "native",
      owner: "reachable",
    },
    {
      id: "bbb",
      project_root: "/code/gone",
      name: "gone",
      branch_context: "detached",
      runtime: "native",
      owner: "unavailable",
    },
  ],
  message: "",
});

function stack(overrides: Partial<StackReport>): StackReport {
  return {
    id: "id",
    projectRoot: "/code/app",
    name: "app",
    branch: "refs/heads/main",
    runtime: "native",
    running: true,
    worktreeExists: true,
    branchExists: true,
    current: false,
    ownProject: true,
    segments: 1,
    ...overrides,
  };
}

describe("parseStackList", () => {
  it("reads the stacks and their running state", () => {
    expect(parseStackList(`Listing stacks...\n${LIST}`)).toEqual([
      {
        id: "aaa",
        projectRoot: "/code/app",
        name: "app",
        branch: "refs/heads/main",
        runtime: "native",
        running: true,
      },
      {
        id: "bbb",
        projectRoot: "/code/gone",
        name: "gone",
        branch: "detached",
        runtime: "native",
        running: false,
      },
    ]);
  });

  it("rejects output without a stacks array", () => {
    expect(() => parseStackList("{}")).toThrow(/no stacks array/);
    expect(() => parseStackList("No stacks.")).toThrow(/no stacks array/);
    expect(() => parseStackList('{"stacks":{}}')).toThrow(/no stacks array/);
  });

  it("skips entries without an id and reads fields that aren't text as empty", () => {
    expect(
      parseStackList(
        JSON.stringify({
          stacks: [null, "aaa", { name: "no id" }, { id: "ccc", name: 7 }],
        }),
      ),
    ).toEqual([
      {
        id: "ccc",
        projectRoot: "",
        name: "",
        branch: "",
        runtime: "",
        running: false,
      },
    ]);
  });
});

describe("branchName", () => {
  it("strips refs/heads/ and keeps anything else", () => {
    expect(branchName("refs/heads/feat/a")).toBe("feat/a");
    expect(branchName("detached")).toBe("detached");
  });
});

describe("reportStacks", () => {
  it("marks the current stack, deleted branches, missing worktrees and segments", async () => {
    const stacks: ManagedStack[] = [
      { ...stack({}), id: "current" },
      { ...stack({}), id: "old", branch: "refs/heads/old" },
      { ...stack({}), id: "gone", projectRoot: "/code/gone" },
      { ...stack({}), id: "sibling", projectRoot: "/code/app-removed" },
    ];

    const run: RunProcess = (_command, args) => {
      const [first, second, third, fourth] = args;

      const respond = (code: number, stdout = ""): ReturnType<RunProcess> =>
        Promise.resolve({ code, stdout, stderr: "" });

      if (second === "--symbolic-full-name") {
        return respond(0, "refs/heads/main\n");
      }

      if (second === "--show-toplevel") {
        return respond(0, "/code/app\n");
      }

      if (first === "worktree") {
        return respond(
          0,
          "worktree /code/app\nHEAD abc\n\nworktree /code/app-feature\n",
        );
      }

      return first === "rev-parse" && third === "--quiet"
        ? respond(fourth === "refs/heads/old" ? 1 : 0)
        : respond(1);
    };

    const reports = await reportStacks(stacks, {
      root: "/code/app",
      env: parseEnv({}),
      run,
      exists: (path) => path !== "/code/gone" && path !== "/code/app-removed",
      memory: {
        supported: true,
        segments: [
          { id: "1", pid: 1, stackId: "current" },
          { id: "2", pid: 2, stackId: "old" },
          { id: "3", pid: 3 },
        ],
      },
    });

    expect(
      reports.map(
        ({
          id,
          current,
          branchExists,
          worktreeExists,
          segments,
          ownProject,
        }) => ({
          id,
          current,
          branchExists,
          worktreeExists,
          segments,
          ownProject,
        }),
      ),
    ).toEqual([
      {
        id: "current",
        current: true,
        branchExists: true,
        worktreeExists: true,
        segments: 1,
        ownProject: true,
      },
      {
        id: "old",
        current: false,
        branchExists: false,
        worktreeExists: true,
        segments: 1,
        ownProject: true,
      },
      {
        id: "gone",
        current: false,
        branchExists: undefined,
        worktreeExists: false,
        segments: 0,
        ownProject: false,
      },
      {
        id: "sibling",
        current: false,
        branchExists: undefined,
        worktreeExists: false,
        segments: 0,
        ownProject: true,
      },
    ]);
  });
});

describe("prunePlan", () => {
  const stacks = [
    stack({ id: "current", current: true }),
    stack({ id: "gone", worktreeExists: false, branchExists: undefined }),
    stack({ id: "deleted", branchExists: false, running: false }),
    stack({ id: "idle" }),
    stack({ id: "stopped", running: false }),
  ];

  it("destroys stacks whose worktree or branch is gone and never the current one", () => {
    expect(
      prunePlan(stacks, { stopIdle: false }).actions.map(
        ({ stack: s, action, reason }) => [s.id, action, reason],
      ),
    ).toEqual([
      ["gone", "destroy", "worktree-missing"],
      ["deleted", "destroy", "branch-deleted"],
    ]);
  });

  it("stops other running stacks with stopIdle", () => {
    expect(
      prunePlan(stacks, { stopIdle: true }).actions.map(
        ({ stack: s, action }) => [s.id, action],
      ),
    ).toEqual([
      ["gone", "destroy"],
      ["deleted", "destroy"],
      ["idle", "stop"],
    ]);
  });

  it("keeps the stacks of other repositories unless allProjects is set", () => {
    const other = [
      stack({ id: "mine", worktreeExists: false }),
      stack({ id: "theirs", worktreeExists: false, ownProject: false }),
    ];

    const plan = prunePlan(other, { stopIdle: false });

    expect(plan.actions.map(({ stack: s }) => s.id)).toEqual(["mine"]);
    expect(plan.otherProjects.map((s) => s.id)).toEqual(["theirs"]);

    expect(
      prunePlan(other, { stopIdle: false, allProjects: true }).actions.map(
        ({ stack: s }) => s.id,
      ),
    ).toEqual(["mine", "theirs"]);
  });
});

describe("emptyStackFolders", () => {
  let home = "";

  beforeEach(async () => {
    home = await mkdtemp(join(tmpdir(), "bsb-stacks-"));
  });

  afterEach(() => rm(home, { recursive: true, force: true }));

  it("finds and removes stack folders that hold only empty folders", async () => {
    const folder = stacksFolder(parseEnv({ SUPABASE_HOME: home }));
    const empty = join(folder, "a".repeat(64));
    const used = join(folder, "b".repeat(64));
    await mkdir(join(empty, "data"), { recursive: true });
    await mkdir(join(used, "data"), { recursive: true });
    await writeFile(join(used, "state.json"), "{}");
    await mkdir(join(folder, "not-a-stack"), { recursive: true });

    expect(emptyStackFolders(folder)).toEqual([empty]);
    expect(removeEmptyStackFolders([empty, used])).toEqual([empty]);
    expect(existsSync(empty)).toBe(false);
    expect(existsSync(used)).toBe(true);
    expect(emptyStackFolders(join(home, "missing"))).toEqual([]);
  });

  it("skips a stack id that names a file, and finds the default folder", async () => {
    const folder = join(home, "stacks");
    await mkdir(folder, { recursive: true });
    await writeFile(join(folder, "c".repeat(64)), "");

    expect(emptyStackFolders(folder)).toEqual([]);
    expect(stacksFolder(undefined, home)).toBe(
      join(home, ".supabase", "stacks"),
    );
    expect(stacksFolder(parseEnv({ SUPABASE_HOME: "" }), home)).toBe(
      join(home, ".supabase", "stacks"),
    );
  });
});
