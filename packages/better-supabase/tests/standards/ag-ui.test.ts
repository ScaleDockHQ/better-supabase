import { describe, expect, it } from "vitest";

import { createAgUiHandler } from "../../src/ai-sdk/protocols/index.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";
import {
  callParts,
  eventsOf,
  postJson,
  protocolSetup,
  runWith,
  scripted,
  textParts,
  THREAD,
  transfer,
  userSession,
  weather,
} from "../ai-sdk/protocols/fakes.ts";
import { problems, validatorFor } from "./validator.ts";

const SCHEMA = `ag-ui-${SPEC_PINS.agUi}.json`;

const event = validatorFor(SCHEMA, "#/$defs/Event");
const runInput = validatorFor(SCHEMA, "#/$defs/RunAgentInput");

const input = (over: Record<string, unknown> = {}) => ({
  threadId: THREAD,
  runId: "run-1",
  protocolVersion: SPEC_PINS.agUi,
  messages: [{ id: "u1", role: "user", content: "Hi" }],
  state: {},
  context: [{ description: "page", value: "home" }],
  tools: [{ name: "openMap", description: "Opens the map" }],
  ...over,
});

describe("AG-UI 1.0", () => {
  it("sends events of the official schema, through an interrupt", async () => {
    const model = scripted([
      [
        { type: "reasoning-start", id: "r" },
        { type: "reasoning-delta", id: "r", delta: "Hm" },
        { type: "reasoning-end", id: "r" },
        ...textParts("Look"),
        ...callParts("c1", "weather", { city: "Delft" }),
      ],
      callParts("c2", "transfer", { amount: 5 }),
      textParts("Paid"),
    ]);

    const { made, caller } = protocolSetup(
      runWith(model, { ...weather, ...transfer }, ["transfer"]),
    );

    const handler = createAgUiHandler({
      assistant: made.assistant,
      resolve: async () => caller(userSession()),
      state: () => ({ seen: true }),
    });

    const first = input();

    expect(problems(runInput, first)).toEqual([]);

    const paused = await eventsOf(await handler(postJson(first)));
    await Promise.all(made.pending);

    // SAFETY: the run ends with the interrupt the next assertions check.
    const { interrupts } = (paused.at(-1)?.["outcome"] ?? {
      interrupts: [],
    }) as { interrupts: { id: string }[] };

    const second = input({
      resume: [
        {
          interruptId: interrupts[0]?.id,
          status: "resolved",
          payload: { approved: true },
        },
      ],
    });

    expect(problems(runInput, second)).toEqual([]);

    const resumed = await eventsOf(await handler(postJson(second)));
    const events = [...paused, ...resumed];

    expect(events.flatMap((sent) => problems(event, sent))).toEqual([]);

    expect(new Set(events.map(({ type }) => type))).toEqual(
      new Set([
        "RUN_STARTED",
        "REASONING_START",
        "REASONING_MESSAGE_START",
        "REASONING_MESSAGE_CONTENT",
        "REASONING_MESSAGE_END",
        "REASONING_END",
        "TEXT_MESSAGE_START",
        "TEXT_MESSAGE_CONTENT",
        "TEXT_MESSAGE_END",
        "TOOL_CALL_START",
        "TOOL_CALL_ARGS",
        "TOOL_CALL_END",
        "TOOL_CALL_RESULT",
        "STATE_DELTA",
        "RUN_FINISHED",
      ]),
    );
  });
});
