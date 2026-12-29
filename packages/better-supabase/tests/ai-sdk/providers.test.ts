import type { Experimental_SandboxSession } from "ai";

import { describe, expect, it, vi } from "vitest";

import { trackedSandbox } from "../../src/ai-sdk/providers.ts";
import { AsyncResult } from "../../src/core/result.ts";

describe("trackedSandbox", () => {
  it("touches the registry row on use, at most every interval", async () => {
    let now = 0;
    const touch = vi.fn(() => AsyncResult.ok(true));

    class Session {
      readonly id = "sbx";
      run(command: string) {
        return Promise.resolve(`ran ${command} in ${this.id}`);
      }
    }

    const session = new Session() as unknown as Experimental_SandboxSession;

    const tracked = trackedSandbox(session, {
      sandboxes: { touch },
      id: "s1",
      every: 1000,
      now: () => now,
    }) as unknown as Session;

    expect(await tracked.run("ls")).toBe("ran ls in sbx");

    now = 500;
    await tracked.run("ls");
    now = 1500;
    await tracked.run("ls");

    expect(tracked.id).toBe("sbx");
    expect(touch).toHaveBeenCalledTimes(2);
    expect(touch).toHaveBeenCalledWith("s1");
  });
});
