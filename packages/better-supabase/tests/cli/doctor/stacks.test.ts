import { mkdir, mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import type { DoctorContext } from "../../../src/cli/doctor/rules.ts";
import type { CliEnv } from "../../../src/cli/env.ts";
import type { SharedMemorySegment } from "../../../src/cli/shm.ts";

import {
  getLocalStackCheck,
  STACK_RULES,
} from "../../../src/cli/doctor/stacks.ts";
import { parseEnv } from "../../../src/cli/env.ts";
import { getSharedMemory } from "../../../src/cli/shm.ts";
import { listStacks } from "../../../src/cli/stacks.ts";

vi.mock(import("../../../src/cli/shm.ts"), async (importOriginal) => ({
  ...(await importOriginal()),
  getSharedMemory: vi.fn<typeof getSharedMemory>(),
}));

vi.mock(import("../../../src/cli/stacks.ts"), async (importOriginal) => ({
  ...(await importOriginal()),
  listStacks: vi.fn<typeof listStacks>(),
}));

const STACK = {
  id: "aed6a8a0a5c343ef9f88",
  projectRoot: "/code/cloud",
  name: "cloud",
  branch: "refs/heads/feat/rebuild",
  runtime: "native",
  running: true,
};

function check(code: string, localStacks: DoctorContext["localStacks"]) {
  const rule = STACK_RULES.find((candidate) => candidate.code === code)!;

  // SAFETY: BS700 and BS701 read only localStacks from the context.
  return rule.check({ localStacks } as DoctorContext);
}

const interlocks = (count: number, stackId?: string): SharedMemorySegment[] =>
  Array.from({ length: count }, (_, index) => ({
    id: String(index),
    pid: index,
    bytes: 56,
    ...(stackId === undefined || index > 0 ? {} : { stackId }),
  }));

describe("BS700", () => {
  it("warns at 24 of 32 segments and names the stacks that hold segments", () => {
    expect(
      check("BS700", {
        memory: {
          supported: true,
          limit: 32,
          segments: interlocks(24, STACK.id),
        },
        stacks: [STACK],
      }),
    ).toEqual([
      {
        target: "kern.sysv.shmmni",
        message:
          "24 of 32 shared memory segments are in use, 1 of them by managed stacks: aed6a8a0a5c3 (feat/rebuild in /code/cloud). Run better-supabase dev stack prune --stop-idle to free them.",
      },
    ]);
  });

  it("stays quiet below the threshold, without a limit, or when skipped", () => {
    expect(
      check("BS700", {
        memory: { supported: true, limit: 32, segments: interlocks(23) },
        stacks: [],
      }),
    ).toEqual([]);
    expect(
      check("BS700", {
        memory: { supported: true, segments: interlocks(40) },
        stacks: [],
      }),
    ).toEqual([]);
    expect(check("BS700", { skipped: "ipcs is not available." })).toEqual([]);
  });

  it("leaves out the stacks when none of the segments belong to one", () => {
    expect(
      check("BS700", {
        memory: { supported: true, limit: 32, segments: interlocks(30) },
        stacks: [],
      }),
    ).toEqual([
      {
        target: "kern.sysv.shmmni",
        message:
          "30 of 32 shared memory segments are in use. Run better-supabase dev stack prune --stop-idle to free them.",
      },
    ]);
  });
});

describe("BS716", () => {
  const EMPTY_FOLDERS = (count: number) => ({
    severity: "info",
    target: "~/.supabase/stacks/empty",
    message: `${String(count)} empty stack folder(s) are left from supabase stack destroy. They hold no memory and no shared memory segment; better-supabase dev stack prune removes them.`,
  });

  it("warns about the stacks of removed folders and notes the empty folders apart", () => {
    expect(
      check("BS716", {
        memory: { supported: true, limit: 32, segments: [] },
        stacks: [STACK],
        orphaned: [STACK, { ...STACK, id: "stopped00000000", running: false }],
        emptyFolders: 3,
      }),
    ).toEqual([
      {
        target: "~/.supabase/stacks",
        message:
          "2 stack(s) belong to a folder that no longer exists, 1 of them still running: aed6a8a0a5c3 (/code/cloud). Run better-supabase dev stack prune.",
      },
      EMPTY_FOLDERS(3),
    ]);
  });

  it("reports empty folders alone at info, so --fail-on warning passes", () => {
    expect(
      check("BS716", {
        memory: { supported: true, limit: 32, segments: [] },
        stacks: [],
        orphaned: [],
        emptyFolders: 2,
      }),
    ).toEqual([EMPTY_FOLDERS(2)]);
  });

  it("keeps the warning for orphaned stacks alone", async () => {
    const findings = await check("BS716", {
      memory: { supported: true, limit: 32, segments: [] },
      stacks: [STACK],
      orphaned: [STACK],
      emptyFolders: 0,
    });

    expect(findings).toHaveLength(1);
    expect(findings[0]).not.toHaveProperty("severity");
    expect(findings[0]?.target).toBe("~/.supabase/stacks");
  });

  it("names stopped stacks when none runs, and counts only folders", async () => {
    const stopped = Array.from({ length: 6 }, (_, index) => ({
      ...STACK,
      id: `stopped${String(index)}0000000`,
      running: false,
    }));

    const [many] = await check("BS716", {
      memory: { supported: true, limit: 32, segments: [] },
      stacks: [STACK],
      orphaned: stopped,
      emptyFolders: 0,
    });

    expect(many?.message).toBe(
      "6 stack(s) belong to a folder that no longer exists, 0 of them still running: stopped00000 (/code/cloud), stopped10000 (/code/cloud), stopped20000 (/code/cloud), stopped30000 (/code/cloud), stopped40000 (/code/cloud) and more (better-supabase dev stack ls lists them). Run better-supabase dev stack prune.",
    );

    const [folders] = await check("BS716", {
      memory: { supported: true, limit: 32, segments: [] },
      stacks: [STACK],
      emptyFolders: 2,
    });

    expect(folders).toEqual(EMPTY_FOLDERS(2));
    expect(check("BS716", undefined)).toEqual([]);
  });

  it("stays quiet without leftovers", () => {
    expect(
      check("BS716", {
        memory: { supported: true, limit: 32, segments: [] },
        stacks: [STACK],
        orphaned: [],
        emptyFolders: 0,
      }),
    ).toEqual([]);
    expect(check("BS716", { skipped: "ipcs is not available." })).toEqual([]);
  });
});

describe("BS701", () => {
  it("flags a stack that keeps its shared buffers in System V memory", async () => {
    const [finding] = await check("BS701", {
      memory: {
        supported: true,
        limit: 32,
        segments: [
          { id: "1", pid: 1, bytes: 56, stackId: STACK.id },
          { id: "2", pid: 1, bytes: 150 * 1024 * 1024, stackId: STACK.id },
          { id: "3", pid: 2, bytes: 56, stackId: "other00000000" },
        ],
      },
      stacks: [STACK],
    });

    expect(finding?.target).toBe(STACK.id);
    expect(finding?.message).toContain(
      "holds 2 shared memory segment(s) (150 MB), so it sets shared_memory_type",
    );
  });

  it("accepts one interlock segment per stack", () => {
    expect(
      check("BS701", {
        memory: {
          supported: true,
          limit: 32,
          segments: interlocks(3, STACK.id),
        },
        stacks: [STACK],
      }),
    ).toEqual([]);
  });

  it("counts segments without a size and names a stack it can't find by id", () => {
    expect(
      check("BS701", {
        memory: {
          supported: true,
          limit: 32,
          segments: [
            { id: "1", pid: 1, stackId: "unknown00000000" },
            { id: "2", pid: 1, stackId: "unknown00000000" },
          ],
        },
        stacks: [],
      }),
    ).toEqual([
      {
        target: "unknown00000000",
        message: expect.stringContaining(
          "holds 2 shared memory segment(s), so it sets",
        ),
      },
    ]);
  });
});

describe("loadLocalStackCheck", () => {
  let home = "";
  let env: CliEnv = {};

  beforeEach(async () => {
    home = await mkdtemp(join(tmpdir(), "bsb-doctor-stacks-"));
    env = parseEnv({ SUPABASE_HOME: home });
    vi.mocked(getSharedMemory).mockReset();
    vi.mocked(listStacks).mockReset().mockResolvedValue([STACK]);
  });

  afterEach(() => rm(home, { recursive: true, force: true }));

  it("skips when ipcs is not available", async () => {
    vi.mocked(getSharedMemory).mockResolvedValue({
      supported: false,
      segments: [],
    });

    expect(await getLocalStackCheck("/code", {})).toEqual({
      skipped: "ipcs is not available.",
    });
  });

  it("reads the stacks, the ones whose folder is gone and the empty folders", async () => {
    const memory = { supported: true, limit: 32, segments: interlocks(2) };
    vi.mocked(getSharedMemory).mockResolvedValue(memory);
    const gone = { ...STACK, id: "gone", projectRoot: join(home, "removed") };
    vi.mocked(listStacks).mockResolvedValue([gone]);
    await mkdir(join(home, "stacks", "c".repeat(64), "data"), {
      recursive: true,
    });

    expect(await getLocalStackCheck("/code", env)).toEqual({
      memory,
      stacks: [gone],
      orphaned: [gone],
      emptyFolders: 1,
    });
  });

  it("treats an unreadable stack list as empty", async () => {
    const memory = { supported: true, limit: 32, segments: interlocks(30) };
    vi.mocked(getSharedMemory).mockResolvedValue(memory);
    vi.mocked(listStacks).mockRejectedValue(new Error("no stacks dir"));

    expect(await getLocalStackCheck("/code", env)).toEqual({
      memory,
      stacks: [],
      orphaned: [],
      emptyFolders: 0,
    });
  });

  it("skips with the reason when reading the segments fails", async () => {
    vi.mocked(getSharedMemory).mockRejectedValue(new Error("ipcs crashed"));

    expect(await getLocalStackCheck("/code", {})).toEqual({
      skipped: "ipcs crashed",
    });
  });
});
