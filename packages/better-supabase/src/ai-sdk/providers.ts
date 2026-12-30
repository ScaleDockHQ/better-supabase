import type { Experimental_SandboxSession } from "ai";

import type { AiSandboxes } from "../blocks/ai-chat/sandboxes.ts";

export interface TrackedSandboxOptions {
  /** The ai-chat block's sandboxes, with a service transport. */
  readonly sandboxes: Pick<AiSandboxes, "touch">;
  /** The `ai_sandboxes` row id from `sandboxes.register`. */
  readonly id: string;
  /** Milliseconds between two touches. Default 30000. */
  readonly every?: number;
  /** The clock, for tests. */
  readonly now?: () => number;
}

/**
 * Wraps an `experimental_sandbox` session so each use marks its registry row
 * used (`sandboxes.touch`, at most every `every` milliseconds). The idle-stop
 * job then stops only sandboxes nobody used for their `idle_seconds`.
 */
export function trackedSandbox<S extends Experimental_SandboxSession>(
  session: S,
  options: TrackedSandboxOptions,
): S {
  const every = options.every ?? 30_000;
  const now = options.now ?? Date.now;
  let last = Number.NEGATIVE_INFINITY;

  const touch = (): void => {
    const at = now();

    if (at - last < every) {
      return;
    }

    last = at;
    void options.sandboxes.touch(options.id);
  };

  return new Proxy(session, {
    get(target, property) {
      // SAFETY: the proxy only forwards reads of the session's own members.
      const value: unknown =
        target[property as keyof Experimental_SandboxSession];

      if (typeof value !== "function") {
        return value;
      }

      return (...args: unknown[]): unknown => {
        touch();

        return value.apply(target, args);
      };
    },
  });
}
