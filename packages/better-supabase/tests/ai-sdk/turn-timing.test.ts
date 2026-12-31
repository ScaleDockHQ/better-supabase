import { describe, expect, it } from "vitest";

import type { TurnStore } from "../../src/ai-sdk/turn-store.ts";
import type { TurnTimingEvent } from "../../src/ai-sdk/turn-timing.ts";

import { runTurnStep } from "../../src/ai-sdk/turn-store.ts";
import { post, setup, userMessage } from "./chat/fakes.ts";

describe("AI SDK turn timing hook", () => {
  it("emits prepare, claim, save, and release timings on createAssistant without altering results", async () => {
    const events: TurnTimingEvent[] = [];

    const { assistant, context, pending } = setup({
      onTurnTiming: (event) => {
        events.push(event);
      },
    });

    const response = await assistant.respond(
      post({ id: "c1", message: userMessage() }),
      context,
    );

    expect(response.status).toBe(200);

    await response.text();
    await Promise.all(pending);

    const phases = events.map((event) => event.phase);

    expect(phases).toContain("claim");
    expect(phases).toContain("prepare");
    expect(phases).toContain("save");
    expect(phases).toContain("release");

    for (const event of events) {
      expect(event.durationMs).toBeGreaterThanOrEqual(0);
      expect(event.ok).toBe(true);
    }
  });

  it("emits claim, save, and release timings on runTurnStep and ignores throwing hooks", async () => {
    const events: TurnTimingEvent[] = [];

    const store: TurnStore<string> = {
      apiVersion: 1,
      claim: async () => ({ claimed: true, streamId: "s-1", runId: "r-1" }),
      save: async () => undefined,
      requestApprovals: async () => undefined,
      decisions: async () => [],
      expireApprovals: async () => [],
      release: async () => undefined,
    };

    const onTurnTiming = (event: TurnTimingEvent): void => {
      events.push(event);
      throw new Error("observer boom");
    };

    const claimed = await runTurnStep(
      store,
      "claim",
      { threadId: "t-1", streamId: "s-1", engine: "workflow" },
      { onTurnTiming },
    );

    await runTurnStep(
      store,
      "save",
      {
        threadId: "t-1",
        message: "hello",
        parentId: "p-1",
        status: "complete",
        runId: "r-1",
      },
      { onTurnTiming },
    );

    await runTurnStep(
      store,
      "release",
      { threadId: "t-1", streamId: "s-1", status: "completed", runId: "r-1" },
      { onTurnTiming },
    );

    expect(claimed.claimed).toBe(true);
    expect(events.map((e) => e.phase)).toEqual(["claim", "save", "release"]);
    expect(events[0]?.engine).toBe("workflow");
  });
});
