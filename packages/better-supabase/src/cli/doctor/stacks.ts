import { existsSync } from "node:fs";

import type { CliEnv } from "../env.ts";
import type { SharedMemorySegment, SharedMemoryUsage } from "../shm.ts";
import type { ManagedStack } from "../stacks.ts";
import type { Rule } from "./rules.ts";

import { errorText } from "../core/errors.ts";
import { getSharedMemory } from "../shm.ts";
import {
  branchName,
  emptyStackFolders,
  listStacks,
  stacksFolder,
} from "../stacks.ts";

/** The segment use and the managed stacks, for BS700, BS701 and BS716. */
export type LocalStackCheck =
  | {
      readonly memory: SharedMemoryUsage;
      readonly stacks: readonly ManagedStack[];
      /** Stacks whose project root no longer exists (BS716). */
      readonly orphaned?: readonly ManagedStack[];
      /** `~/.supabase/stacks/<id>` folders that hold no file (BS716). */
      readonly emptyFolders?: number;
    }
  | { readonly skipped: string };

/**
 * The share of the segment limit in use from which BS700 warns: 24 of the 32
 * macOS allows, which leaves room for a shadow database and a test stack.
 */
const SEGMENT_WARNING_SHARE = 0.75;

/**
 * Larger than the interlock segment every postmaster keeps (56 bytes), so the
 * stack keeps its shared buffers in System V memory.
 */
const SYSV_SEGMENT_BYTES = 1024 * 1024;

const nearLimit = (memory: SharedMemoryUsage): boolean =>
  memory.limit !== undefined &&
  memory.segments.length >= memory.limit * SEGMENT_WARNING_SHARE;

function segmentsByStack(
  segments: readonly SharedMemorySegment[],
): ReadonlyMap<string, readonly SharedMemorySegment[]> {
  const byStack = new Map<string, SharedMemorySegment[]>();

  for (const segment of segments) {
    if (segment.stackId !== undefined) {
      byStack.set(segment.stackId, [
        ...(byStack.get(segment.stackId) ?? []),
        segment,
      ]);
    }
  }

  return byStack;
}

/** Stacks that hold more than the interlock segment, so they use `sysv`. */
function sysvStacks(
  memory: SharedMemoryUsage,
): readonly (readonly [string, readonly SharedMemorySegment[]])[] {
  return [...segmentsByStack(memory.segments)].filter(
    ([, segments]) =>
      segments.length > 1 ||
      segments.some((segment) => (segment.bytes ?? 0) > SYSV_SEGMENT_BYTES),
  );
}

export async function getLocalStackCheck(
  root: string,
  env: CliEnv,
): Promise<LocalStackCheck> {
  try {
    const memory = await getSharedMemory(root, env);

    if (!memory.supported) {
      return { skipped: "ipcs is not available." };
    }

    const stacks = await listStacks(root, env).catch(() => []);

    const orphaned = stacks.filter(
      (stack) => stack.projectRoot !== "" && !existsSync(stack.projectRoot),
    );

    return {
      memory,
      stacks,
      orphaned,
      emptyFolders: emptyStackFolders(stacksFolder(env)).length,
    };
  } catch (cause) {
    return { skipped: errorText(cause) };
  }
}

function stackName(id: string, stacks: readonly ManagedStack[]): string {
  const stack = stacks.find((each) => each.id === id);

  return stack === undefined
    ? id.slice(0, 12)
    : `${id.slice(0, 12)} (${branchName(stack.branch)} in ${stack.projectRoot})`;
}

/** Stacks BS700 names before it points at `stack ls`. */
const NAMED_STACKS = 5;

const megabytes = (bytes: number): string =>
  `${(bytes / (1024 * 1024)).toFixed(0)} MB`;

/** Stacks BS716 names before it points at `stack ls`. */
const NAMED_ORPHANS = 5;

/** Checks on the machine's local stacks (BS700, BS701, BS716). */
export const STACK_RULES: readonly Rule[] = [
  {
    code: "BS700",
    severity: "warning",
    title: "Shared memory segments almost used up",
    description:
      "Every running Postgres holds one System V shared memory segment, even with shared_memory_type = mmap. When the segment limit (32 on macOS) is reached, the next stack or shadow database fails with `could not create shared memory segment: No space left on device`. Prune stacks you no longer need with `better-supabase dev stack prune --stop-idle`, or raise the limit (`kern.sysv.shmmni` on macOS, `kernel.shmmni` on Linux).",
    check: ({ localStacks }) => {
      if (
        localStacks === undefined ||
        "skipped" in localStacks ||
        !nearLimit(localStacks.memory)
      ) {
        return [];
      }

      const { memory, stacks } = localStacks;

      const holders = [...segmentsByStack(memory.segments).keys()].map((id) =>
        stackName(id, stacks),
      );

      const named = holders.slice(0, NAMED_STACKS).join(", ");

      const more =
        holders.length > NAMED_STACKS
          ? ` and ${String(holders.length - NAMED_STACKS)} more (better-supabase dev stack ls lists them)`
          : "";

      return [
        {
          target: "kern.sysv.shmmni",
          message: `${String(memory.segments.length)} of ${String(memory.limit)} shared memory segments are in use${holders.length === 0 ? "" : `, ${String(holders.length)} of them by managed stacks: ${named}${more}`}. Run better-supabase dev stack prune --stop-idle to free them.`,
        },
      ];
    },
  },
  {
    code: "BS701",
    severity: "warning",
    title: "Local stack uses System V shared memory",
    description:
      "A stack whose Postgres runs with shared_memory_type or dynamic_shared_memory_type set to sysv holds its shared buffers and parallel query memory in System V segments, which fills the segment limit quickly. The defaults on macOS and Linux are mmap and posix; remove the override from the stack's Postgres settings.",
    check: ({ localStacks }) =>
      localStacks === undefined || "skipped" in localStacks
        ? []
        : sysvStacks(localStacks.memory).map(([id, segments]) => {
            const bytes = segments.reduce(
              (sum, segment) => sum + (segment.bytes ?? 0),
              0,
            );

            return {
              target: id,
              message: `Stack ${stackName(id, localStacks.stacks)} holds ${String(segments.length)} shared memory segment(s)${bytes > 0 ? ` (${megabytes(bytes)})` : ""}, so it sets shared_memory_type or dynamic_shared_memory_type to sysv. Use mmap and posix, the defaults.`,
            };
          }),
  },
  {
    code: "BS716",
    severity: "warning",
    title: "Stacks of removed checkouts",
    description:
      "The Supabase CLI keeps a stack's data after its checkout is deleted, and a stack host that was running keeps running, holding memory and a shared memory segment. Run `better-supabase dev stack prune` to destroy this repository's leftover stacks; `--all-projects` also destroys other repositories' stacks. The empty `~/.supabase/stacks/<id>` folders that `supabase stack destroy` leaves behind hold nothing, so they are reported apart at info severity; `dev stack prune` removes them too.",
    check: ({ localStacks }) => {
      if (localStacks === undefined || "skipped" in localStacks) {
        return [];
      }

      const orphaned = localStacks.orphaned ?? [];
      const folders = localStacks.emptyFolders ?? 0;
      const running = orphaned.filter((stack) => stack.running);

      const named = (running.length > 0 ? running : orphaned)
        .slice(0, NAMED_ORPHANS)
        .map((stack) => `${stack.id.slice(0, 12)} (${stack.projectRoot})`)
        .join(", ");

      return [
        ...(orphaned.length === 0
          ? []
          : [
              {
                target: "~/.supabase/stacks",
                message: `${String(orphaned.length)} stack(s) belong to a folder that no longer exists, ${String(running.length)} of them still running: ${named}${orphaned.length > NAMED_ORPHANS ? " and more (better-supabase dev stack ls lists them)" : ""}. Run better-supabase dev stack prune.`,
              },
            ]),
        // An empty folder holds no memory, so a fresh CI runner whose job
        // destroyed its own stack must not fail `--fail-on warning` on it.
        ...(folders === 0
          ? []
          : [
              {
                severity: "info" as const,
                target: "~/.supabase/stacks/empty",
                message: `${String(folders)} empty stack folder(s) are left from supabase stack destroy. They hold no memory and no shared memory segment; better-supabase dev stack prune removes them.`,
              },
            ]),
      ];
    },
  },
];
