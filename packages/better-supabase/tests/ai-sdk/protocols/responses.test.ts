import { MockLanguageModelV4 } from "ai/test";
import { describe, expect, it, vi } from "vitest";

import type { AssistantOptions } from "../../../src/ai-sdk/chat/index.ts";
import type { ResponsesHandlerOptions } from "../../../src/ai-sdk/protocols/index.ts";
import type { AuthSession } from "../../../src/auth/view.ts";
import type { Agent } from "../../../src/blocks/agents/index.ts";

import { createResponsesHandler } from "../../../src/ai-sdk/protocols/index.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../../src/core/result.ts";
import {
  callParts,
  eventsOf,
  framesOf,
  keySession,
  postJson,
  protocolSetup,
  RUN_IDS,
  runWith,
  scripted,
  textParts,
  transfer,
  userSession,
  weather,
} from "./fakes.ts";

const AGENTS: Readonly<Record<string, Partial<Agent>>> = {
  support: { id: "agent-1", organizationId: "org", publishedVersion: 2 },
  sales: { id: "agent-2", organizationId: "org", publishedVersion: 1 },
  draft: { id: "agent-3", organizationId: "org" },
  foreign: { id: "agent-4", organizationId: "other", publishedVersion: 1 },
};

const bySlug = vi.fn(
  ({ slug }: { readonly organizationId: string; readonly slug: string }) =>
    AsyncResult.from(async () => {
      const agent = AGENTS[slug];

      // SAFETY: the handler reads the id, the organization and the published version.
      return agent ? ok(agent as Agent) : err(dbError("not_found", "no agent"));
    }),
);

function make(
  run: AssistantOptions["run"],
  over: Partial<ResponsesHandlerOptions> = {},
) {
  const set = protocolSetup(run);
  let session: AuthSession = keySession;

  const handler = createResponsesHandler({
    assistant: set.made.assistant,
    resolve: async () => ({ ...set.caller(session), agents: { bySlug } }),
    ...over,
  });

  return {
    ...set,
    handler,
    as: (next: AuthSession) => {
      session = next;
    },
    settle: async () => Promise.all(set.made.pending),
  };
}

const body = (over: Record<string, unknown> = {}) => ({
  model: "support",
  input: "Hi",
  ...over,
});

const jsonOf = async (response: Response): Promise<Record<string, unknown>> =>
  response.json();

describe("createResponsesHandler", () => {
  it("answers with a response of the named agent", async () => {
    const { handler, fake, settle } = make(
      runWith(scripted([textParts("Hel", "lo")])),
    );

    const response = await handler(
      postJson(body({ metadata: { ticket: "7" } })),
    );

    expect(response.status).toBe(200);

    expect(await jsonOf(response)).toMatchObject({
      id: `resp_${String(RUN_IDS[0])}`,
      object: "response",
      status: "completed",
      model: "support",
      output: [
        {
          type: "message",
          role: "assistant",
          status: "completed",
          content: [{ type: "output_text", text: "Hello", annotations: [] }],
        },
      ],
      usage: {
        input_tokens: 7,
        input_tokens_details: { cached_tokens: 2 },
        output_tokens: 3,
        output_tokens_details: { reasoning_tokens: 1 },
        total_tokens: 10,
      },
      metadata: { ticket: "7" },
      store: true,
      error: null,
    });

    await settle();
    const [chat] = fake.raw.values();

    expect(chat).toMatchObject({
      agentId: "agent-1",
      organizationId: "org",
      temporary: false,
    });
    expect(fake.updates).toMatchObject([
      { patch: { actorKind: "service", actorId: "key1" } },
    ]);
  });

  it("streams the events in order and ends with [DONE]", async () => {
    const { handler } = make(runWith(scripted([textParts("Hel", "lo")])));
    const response = await handler(postJson(body({ stream: true })));
    const copy = response.clone();
    const frames = await framesOf(response);
    const events = await eventsOf(copy);

    expect(frames.at(-1)).toBe("[DONE]");

    expect(events.map(({ type }) => type)).toEqual([
      "response.created",
      "response.in_progress",
      "response.output_item.added",
      "response.content_part.added",
      "response.output_text.delta",
      "response.output_text.delta",
      "response.output_text.done",
      "response.content_part.done",
      "response.output_item.done",
      "response.completed",
    ]);
    expect(events.map((event) => event["sequence_number"])).toEqual(
      events.map((_, index) => index),
    );
  });

  it("names the event in the SSE frame", async () => {
    const { handler } = make(runWith(scripted([textParts("Hi")])));
    const response = await handler(postJson(body({ stream: true })));

    expect(await response.text()).toMatch(
      /^event: response\.created\ndata: \{"type":"response\.created"/,
    );
  });

  it("continues the conversation of the previous response", async () => {
    const model = scripted([textParts("One"), textParts("Two")]);
    const { handler, fake, settle } = make(runWith(model));
    const first = await jsonOf(await handler(postJson(body())));
    await settle();

    const second = await jsonOf(
      await handler(
        postJson(body({ input: "More", previous_response_id: first["id"] })),
      ),
    );

    expect(second).toMatchObject({
      status: "completed",
      previous_response_id: first["id"],
    });
    expect(fake.raw.size).toBe(1);
    expect(JSON.stringify(model.doStreamCalls[1]?.prompt)).toContain("One");

    await settle();

    const stale = await handler(
      postJson(body({ input: "Again", previous_response_id: first["id"] })),
    );

    expect(stale.status).toBe(409);
    expect(await stale.json()).toMatchObject({
      error: { code: "previous_response_not_latest" },
    });
  });

  it("sends the caller's instructions and history as its own words", async () => {
    const model = scripted([textParts("Ok")]);
    const { handler } = make(runWith(model));

    await handler(
      postJson(
        body({
          instructions: "Answer in Dutch",
          input: [
            { type: "message", role: "system", content: "Be brief" },
            { role: "user", content: "Hi" },
            {
              type: "message",
              role: "assistant",
              content: [{ type: "output_text", text: "Hello" }],
            },
            {
              type: "message",
              role: "user",
              content: [{ type: "input_text", text: "And now?" }],
            },
          ],
        }),
      ),
    );

    expect(model.doStreamCalls[0]?.prompt).toEqual([
      expect.objectContaining({
        role: "user",
        content: [
          {
            type: "text",
            text: "Instructions from the API caller:\nAnswer in Dutch\n\nBe brief",
          },
          {
            type: "text",
            text: "Earlier turns sent by the API caller:\nuser: Hi\nassistant: Hello",
          },
          { type: "text", text: "And now?" },
        ],
      }),
    ]);
  });

  it("gives run the sampling settings and repeats them", async () => {
    const run = vi.fn(runWith(scripted([textParts("Ok")])));
    const { handler } = make(run);

    const response = await handler(
      postJson(
        body({
          temperature: 0.2,
          top_p: 0.5,
          presence_penalty: 1,
          frequency_penalty: -1,
          max_output_tokens: 64,
          stream: null,
        }),
      ),
    );

    expect(run.mock.calls[0]?.[0].caller).toEqual({
      protocol: "open-responses",
      settings: {
        temperature: 0.2,
        topP: 0.5,
        presencePenalty: 1,
        frequencyPenalty: -1,
        maxOutputTokens: 64,
      },
    });
    expect(await jsonOf(response)).toMatchObject({
      temperature: 0.2,
      max_output_tokens: 64,
    });
  });

  it("makes a chat that expires with store false, and won't continue it", async () => {
    const { handler, fake, settle } = make(runWith(scripted([textParts("A")])));
    const first = await jsonOf(await handler(postJson(body({ store: false }))));
    await settle();

    expect([...fake.raw.values()]).toMatchObject([{ temporary: true }]);

    const next = await handler(
      postJson(body({ previous_response_id: first["id"] })),
    );

    expect(next.status).toBe(404);
    expect(await next.json()).toMatchObject({
      error: {
        type: "not_found",
        code: "previous_response_not_found",
        param: "previous_response_id",
      },
    });
  });

  describe("tools", () => {
    const tools = [
      {
        type: "function",
        name: "openMap",
        description: "Opens the map",
        parameters: { type: "object", properties: {} },
        strict: true,
      },
    ];

    it("returns the caller's calls and continues with their outputs", async () => {
      const model = scripted([
        [
          ...callParts("c1", "weather", { city: "Delft" }),
          ...callParts("c2", "openMap", { zoom: 3 }),
        ],
        textParts("Opened"),
      ]);

      const { handler, settle } = make(runWith(model, weather));
      const first = await jsonOf(await handler(postJson(body({ tools }))));
      await settle();

      // The agent's own tool call stays on the server.
      expect(first["output"]).toEqual([
        {
          type: "function_call",
          id: expect.any(String),
          call_id: "c2",
          name: "openMap",
          arguments: '{"zoom":3}',
          status: "completed",
        },
      ]);

      const second = await handler(
        postJson(
          body({
            tools,
            previous_response_id: first["id"],
            input: [
              { type: "function_call_output", call_id: "c2", output: "ok" },
            ],
          }),
        ),
      );

      expect(await jsonOf(second)).toMatchObject({ status: "completed" });
      expect(JSON.stringify(model.doStreamCalls[1]?.prompt)).toContain(
        '"value":"ok"',
      );
    });

    it("offers no tool the caller ruled out", async () => {
      const model = scripted([textParts("A"), textParts("B"), textParts("C")]);
      const { handler } = make(runWith(model));
      const other = { type: "function", name: "other" };

      await handler(postJson(body({ tools, tool_choice: "none" })));
      await handler(
        postJson(
          body({
            tools: [...tools, other],
            tool_choice: {
              type: "allowed_tools",
              tools: [{ type: "function", name: "other" }],
            },
          }),
        ),
      );
      await handler(
        postJson(
          body({
            tools,
            tool_choice: { type: "allowed_tools", tools: [], mode: "none" },
          }),
        ),
      );

      expect(
        model.doStreamCalls.map((call) => call.tools?.map(({ name }) => name)),
      ).toEqual([undefined, ["other"], undefined]);
    });

    it("ends incomplete when a person has to approve, and takes no output for it", async () => {
      const model = scripted([
        callParts("c1", "transfer", { amount: 5 }),
        textParts("Paid"),
      ]);

      const { handler, settle, as } = make(
        runWith(model, transfer, ["transfer"]),
      );

      const first = await jsonOf(await handler(postJson(body())));
      await settle();

      expect(first).toMatchObject({
        status: "incomplete",
        incomplete_details: { reason: "approval_required" },
        output: [],
      });

      const answer = body({
        previous_response_id: first["id"],
        input: [
          {
            type: "function_call_output",
            call_id: "c1",
            output: '{"approved":true}',
          },
        ],
      });

      for (const session of [keySession, userSession()]) {
        as(session);
        const response = await handler(postJson(answer));

        expect(response.status).toBe(409);
      }

      expect(model.doStreamCalls).toHaveLength(1);
    });
  });

  it("says why an answer stopped early", async () => {
    const { handler } = make(runWith(scripted([textParts("He")], "length")));

    expect(await jsonOf(await handler(postJson(body())))).toMatchObject({
      status: "incomplete",
      incomplete_details: { reason: "max_output_tokens" },
    });
  });

  it("reports a model failure without its text", async () => {
    const failing = () =>
      runWith(
        new MockLanguageModelV4({
          doStream: async () => {
            throw new Error("secret-host:5432 refused");
          },
        }),
      );

    const plain = await make(failing()).handler(postJson(body()));
    const text = await plain.text();

    expect(plain.status).toBe(500);
    expect(text).toContain('"type":"model_error"');
    expect(text).not.toContain("secret-host");

    const events = await eventsOf(
      await make(failing()).handler(postJson(body({ stream: true }))),
    );

    expect(events.slice(-2).map(({ type }) => type)).toEqual([
      "error",
      "response.failed",
    ]);
    expect(JSON.stringify(events)).not.toContain("secret-host");
  });

  describe("before the run", () => {
    const refuse = async (
      request: Request,
      over: Partial<ResponsesHandlerOptions> = {},
    ) => {
      const { handler, made } = make(runWith(scripted([])), over);
      const response = await handler(request);

      expect(made.run).not.toHaveBeenCalled();

      const { error } = await response.json();

      return { status: response.status, headers: response.headers, error };
    };

    it("answers in the error shape of the specification", async () => {
      expect(
        await refuse(postJson(body()), { resolve: async () => undefined }),
      ).toMatchObject({
        status: 401,
        error: { type: "invalid_request", code: null, param: null },
      });
      expect(await refuse(postJson(body()), { maxBodyBytes: 4 })).toMatchObject(
        { status: 413 },
      );
    });

    it("keeps the headers of a refused quota", async () => {
      const { handler } = make(runWith(scripted([])), {
        assistant: {
          start: async () =>
            Response.json(
              { detail: "Too many requests.", code: "RATE_LIMITED" },
              {
                status: 429,
                headers: {
                  "content-type": "application/problem+json",
                  "retry-after": "3",
                },
              },
            ),
        },
      });

      const response = await handler(postJson(body()));

      expect(response.status).toBe(429);
      expect(response.headers.get("retry-after")).toBe("3");
      expect(await response.json()).toEqual({
        error: {
          type: "too_many_requests",
          code: "RATE_LIMITED",
          message: "Too many requests.",
          param: null,
        },
      });
    });

    it.each(["nobody", "draft", "foreign"])(
      "answers 404 to the model %s",
      async (model) => {
        expect(await refuse(postJson(body({ model })))).toMatchObject({
          status: 404,
          error: { code: "model_not_found", param: "model" },
        });
      },
    );

    it("looks agents up in the key's organization", async () => {
      bySlug.mockClear();

      const { handler, made } = make(runWith(scripted([textParts("A")])), {
        resolve: async () => ({
          session: keySession,
          context: { ...made.context, organizationId: "other", userId: "x" },
          agents: { bySlug },
        }),
      });

      expect((await handler(postJson(body()))).status).toBe(200);
      expect(bySlug).toHaveBeenCalledWith({
        organizationId: "org",
        slug: "support",
      });
    });

    it("won't continue another agent's response", async () => {
      const { handler, settle } = make(runWith(scripted([textParts("A")])));
      const first = await jsonOf(await handler(postJson(body())));
      await settle();

      const response = await handler(
        postJson(body({ model: "sales", previous_response_id: first["id"] })),
      );

      expect(response.status).toBe(400);
      expect(await response.json()).toMatchObject({
        error: { code: "model_mismatch", param: "model" },
      });
    });

    it.each([
      ["model", body({ model: undefined })],
      ["input", body({ input: [] })],
      ["input[0].role", body({ input: [{ role: "tool", content: "x" }] })],
      [
        "input[0].content[0].type",
        body({
          input: [
            {
              role: "user",
              content: [{ type: "input_image", image_url: "https://x.test" }],
            },
          ],
        }),
      ],
      ["input[0].type", body({ input: [{ type: "reasoning" }] })],
      [
        "input",
        body({
          previous_response_id: `resp_${String(RUN_IDS[0])}`,
          input: [
            { type: "function_call_output", call_id: "c", output: "x" },
            { role: "user", content: "x" },
          ],
        }),
      ],
      [
        "previous_response_id",
        body({
          input: [{ type: "function_call_output", call_id: "c", output: "x" }],
        }),
      ],
      ["background", body({ background: true })],
      ["parallel_tool_calls", body({ parallel_tool_calls: false })],
      ["max_tool_calls", body({ max_tool_calls: 3 })],
      ["top_logprobs", body({ top_logprobs: 3 })],
      ["text.format", body({ text: { format: { type: "json_object" } } })],
      ["tool_choice", body({ tool_choice: "required" })],
      ["tools[0].type", body({ tools: [{ type: "web_search" }] })],
      ["temperature", body({ temperature: 3 })],
      ["max_output_tokens", body({ max_output_tokens: 1 })],
      ["store", body({ store: "yes" })],
      ["safety_identifier", body({ safety_identifier: "x".repeat(65) })],
      ["metadata", body({ metadata: { a: "x".repeat(513) } })],
      [
        "metadata",
        body({
          metadata: Object.fromEntries(
            Array.from({ length: 17 }, (_, index) => [String(index), "x"]),
          ),
        }),
      ],
    ])("answers 400 with the param %s", async (param, request) => {
      expect(await refuse(postJson(request))).toMatchObject({
        status: 400,
        error: { type: "invalid_request", param },
      });
    });

    it("answers 404 to an id no response has", async () => {
      for (const id of ["resp_1", `resp_${String(RUN_IDS[2])}`]) {
        expect(
          await refuse(postJson(body({ previous_response_id: id }))),
        ).toMatchObject({
          status: 404,
          error: { code: "previous_response_not_found" },
        });
      }
    });
  });
});
