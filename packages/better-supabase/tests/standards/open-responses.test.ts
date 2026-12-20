import { describe, expect, it } from "vitest";

import type { Agent } from "../../src/blocks/agents/index.ts";

import { createResponsesHandler } from "../../src/ai-sdk/protocols/index.ts";
import { AsyncResult, ok } from "../../src/core/result.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";
import {
  callParts,
  eventsOf,
  keySession,
  postJson,
  protocolSetup,
  runWith,
  scripted,
  textParts,
} from "../ai-sdk/protocols/fakes.ts";
import { problems, validatorFor } from "./validator.ts";

const SCHEMA = `open-responses-${SPEC_PINS.openResponses}.json`;

const schema = (name: string) =>
  validatorFor(SCHEMA, `#/components/schemas/${name}`);

/** `response.output_text.delta` is `ResponseOutputTextDeltaStreamingEvent`. */
const eventSchema = (type: string) => {
  const name = type
    .split(/[._]/)
    .map((word) => `${word.slice(0, 1).toUpperCase()}${word.slice(1)}`)
    .join("");

  return schema(`${name}StreamingEvent`);
};

const tools = [
  { type: "function", name: "openMap", parameters: { type: "object" } },
];

describe("Open Responses 2026-04-24", () => {
  const handlerOf = (model: ReturnType<typeof scripted>) => {
    const { made, caller } = protocolSetup(runWith(model));

    return createResponsesHandler({
      assistant: made.assistant,
      resolve: async () => ({
        ...caller(keySession),
        agents: {
          bySlug: () =>
            AsyncResult.from(async () =>
              ok(
                // SAFETY: the fields the handler reads.
                {
                  id: "agent-1",
                  organizationId: "org",
                  publishedVersion: 1,
                } as Agent,
              ),
            ),
        },
      }),
    });
  };

  it("returns a ResponseResource of the official schema", async () => {
    const request = {
      model: "support",
      input: [{ type: "message", role: "user", content: "Hi" }],
      tools,
      temperature: 0.5,
    };

    expect(problems(schema("CreateResponseBody"), request)).toEqual([]);

    const response = await handlerOf(
      scripted([
        [...textParts("Look"), ...callParts("c1", "openMap", { zoom: 1 })],
      ]),
    )(postJson(request));

    expect(problems(schema("ResponseResource"), await response.json())).toEqual(
      [],
    );
  });

  it("streams events of the official schemas", async () => {
    const events = await eventsOf(
      await handlerOf(
        scripted([
          [...textParts("Look"), ...callParts("c1", "openMap", { zoom: 1 })],
        ]),
      )(postJson({ model: "support", input: "Hi", tools, stream: true })),
    );

    expect(events).toHaveLength(13);

    expect(
      events.flatMap((sent) =>
        problems(eventSchema(String(sent["type"])), sent),
      ),
    ).toEqual([]);
  });

  it("refuses in the official error shape", async () => {
    const response = await handlerOf(scripted([]))(
      postJson({ model: "support", input: "Hi", background: true }),
    );

    const { error } = await response.json();

    expect(problems(schema("ErrorPayload"), error)).toEqual([]);
  });
});
