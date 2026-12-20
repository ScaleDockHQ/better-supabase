import { MockLanguageModelV4 } from "ai/test";
import { describe, expect, it, vi } from "vitest";

import type { AssistantOptions } from "../../../src/ai-sdk/chat/index.ts";
import type {
  AgUiHandlerOptions,
  ProtocolCaller,
} from "../../../src/ai-sdk/protocols/index.ts";
import type { AuthSession } from "../../../src/auth/view.ts";

import { createAgUiHandler } from "../../../src/ai-sdk/protocols/index.ts";
import {
  callParts,
  eventsOf,
  keySession,
  postJson,
  protocolSetup,
  runWith,
  scripted,
  textParts,
  THREAD,
  transfer,
  userSession,
  weather,
} from "./fakes.ts";

const input = (over: Record<string, unknown> = {}) => ({
  threadId: THREAD,
  runId: "client-run",
  protocolVersion: "1.0",
  messages: [{ id: "u1", role: "user", content: "Hi" }],
  ...over,
});

function make(
  run: AssistantOptions["run"],
  over: Partial<AgUiHandlerOptions> = {},
) {
  const set = protocolSetup(run);
  let session: AuthSession = userSession();

  const handler = createAgUiHandler({
    assistant: set.made.assistant,
    resolve: async () => set.caller(session),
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

const typesOf = (events: readonly Record<string, unknown>[]) =>
  events.map(({ type }) => type);

describe("createAgUiHandler", () => {
  it("runs the thread's chat and streams the answer", async () => {
    const { handler, fake, settle } = make(
      runWith(scripted([textParts("Hel", "lo")])),
      { agentId: "agent-1" },
    );

    const response = await handler(postJson(input({ parentRunId: "p1" })));

    expect(response.status).toBe(200);

    expect(response.headers.get("content-type")).toContain("text/event-stream");

    const events = await eventsOf(response);

    expect(typesOf(events)).toEqual([
      "RUN_STARTED",
      "TEXT_MESSAGE_START",
      "TEXT_MESSAGE_CONTENT",
      "TEXT_MESSAGE_CONTENT",
      "TEXT_MESSAGE_END",
      "RUN_FINISHED",
    ]);
    expect(events[0]).toEqual({
      type: "RUN_STARTED",
      threadId: THREAD,
      runId: "client-run",
      protocolVersion: "1.0",
      parentRunId: "p1",
    });
    expect(events.at(-1)).toMatchObject({
      runId: "client-run",
      outcome: { type: "success" },
      usage: [{ inputTokens: 7, outputTokens: 3, cachedInputTokens: 2 }],
    });

    await settle();

    expect(fake.raw.get(THREAD)).toMatchObject({
      organizationId: "org",
      agentId: "agent-1",
    });
    expect(fake.saved).toHaveLength(1);
    expect(fake.released).toHaveLength(1);
    // The user started the run, so no other actor is recorded.
    expect(fake.updates).toEqual([]);
  });

  it("streams tool calls, their results and the shared state", async () => {
    const { handler } = make(
      runWith(
        scripted([
          callParts("c1", "weather", { city: "Delft" }),
          textParts("21"),
        ]),
        weather,
      ),
      {
        state: (state, { toolName, output }) => ({
          ...(state as object),
          [toolName]: output as { city: string },
        }),
      },
    );

    const events = await eventsOf(
      await handler(postJson(input({ state: { open: true } }))),
    );

    expect(events).toContainEqual({
      type: "TOOL_CALL_START",
      toolCallId: "c1",
      toolCallName: "weather",
    });
    expect(events).toContainEqual({
      type: "TOOL_CALL_ARGS",
      toolCallId: "c1",
      delta: '{"city":"Delft"}',
    });
    expect(
      events.find(({ type }) => type === "TOOL_CALL_RESULT"),
    ).toMatchObject({
      toolCallId: "c1",
      content: '{"city":"Delft","degrees":21}',
    });
    expect(events.find(({ type }) => type === "STATE_DELTA")).toEqual({
      type: "STATE_DELTA",
      delta: [
        { op: "add", path: "/weather", value: { city: "Delft", degrees: 21 } },
      ],
    });
  });

  it("snapshots the state when the client sent none", async () => {
    const { handler } = make(
      runWith(
        scripted([callParts("c1", "weather", { city: "Delft" }), textParts()]),
        weather,
      ),
      { state: () => ({ done: true }) },
    );

    expect(
      (await eventsOf(await handler(postJson(input())))).find(
        ({ type }) => type === "STATE_SNAPSHOT",
      ),
    ).toEqual({ type: "STATE_SNAPSHOT", snapshot: { done: true } });
  });

  describe("approvals", () => {
    const paused = async () => {
      const model = scripted([
        callParts("c1", "transfer", { amount: 5 }),
        textParts("Paid"),
      ]);

      const made = make(runWith(model, transfer, ["transfer"]));
      const events = await eventsOf(await made.handler(postJson(input())));
      await made.settle();
      const finished = events.at(-1);

      // SAFETY: the test reads the shape it just asserted.
      const { interrupts } = (finished?.["outcome"] ?? { interrupts: [] }) as {
        interrupts: { id: string; toolCallId: string }[];
      };

      return { ...made, model, events, interrupts };
    };

    const resume = (id: string, approved = true) =>
      input({
        runId: "client-run-2",
        resume: [
          { interruptId: id, status: "resolved", payload: { approved } },
        ],
      });

    it("ends the run with an interrupt and runs nothing", async () => {
      const { events, interrupts } = await paused();

      expect(interrupts).toEqual([
        {
          id: expect.any(String),
          reason: "approval",
          toolCallId: "c1",
          responseSchema: expect.objectContaining({ required: ["approved"] }),
        },
      ]);
      expect(typesOf(events)).not.toContain("TOOL_CALL_RESULT");
    });

    it("runs the tool once the user approves", async () => {
      const { handler, interrupts, fake, settle } = await paused();

      const events = await eventsOf(
        await handler(postJson(resume(interrupts[0]?.id ?? ""))),
      );

      expect(
        events.find(({ type }) => type === "TOOL_CALL_RESULT"),
      ).toMatchObject({ toolCallId: "c1", content: '{"paid":5}' });
      expect(events.at(-1)).toMatchObject({ outcome: { type: "success" } });

      await settle();

      expect(fake.saved).toHaveLength(2);
    });

    it("denies on a cancelled interrupt", async () => {
      const { handler, interrupts } = await paused();

      const events = await eventsOf(
        await handler(
          postJson(
            input({
              resume: [{ interruptId: interrupts[0]?.id, status: "cancelled" }],
            }),
          ),
        ),
      );

      expect(
        events.some(
          ({ type, content }) =>
            type === "TOOL_CALL_RESULT" && content === '{"paid":5}',
        ),
      ).toBe(false);
    });

    it.each([
      ["an API key", keySession],
      ["an OAuth client", userSession({ client_id: "claude" })],
      [
        "an agent",
        userSession(
          { act: { sub: "bot", kind: "agent" } },
          { actor: { kind: "agent", id: "bot", tools: [], readOnly: true } },
        ),
      ],
      [
        "a support session",
        userSession({}, { actor: { kind: "support", id: "admin" } }),
      ],
    ])("refuses the decision of %s", async (_name, session) => {
      const { handler, as, interrupts, model } = await paused();
      as(session);

      const response = await handler(postJson(resume(interrupts[0]?.id ?? "")));

      expect(response.status).toBe(403);
      expect(await response.json()).toMatchObject({
        code: "ACTOR_APPROVAL_FORBIDDEN",
      });
      expect(model.doStreamCalls).toHaveLength(1);
    });

    it("refuses a new message, an unknown interrupt and a tool output in its place", async () => {
      const { handler, model } = await paused();

      const message = await handler(
        postJson(
          input({ messages: [{ id: "u2", role: "user", content: "Go on" }] }),
        ),
      );

      const unknown = await handler(postJson(resume("other")));

      const output = await handler(
        postJson(
          input({
            messages: [
              { id: "t1", role: "tool", toolCallId: "c1", content: "paid" },
            ],
          }),
        ),
      );

      expect([message.status, unknown.status, output.status]).toEqual([
        409, 409, 409,
      ]);
      expect(await message.json()).toMatchObject({
        code: "AI_APPROVAL_PENDING",
      });
      expect(await unknown.json()).toMatchObject({
        code: "AI_APPROVAL_NOT_PENDING",
      });
      expect(await output.json()).toMatchObject({
        code: "AI_TOOL_OUTPUT_NOT_PENDING",
      });
      expect(model.doStreamCalls).toHaveLength(1);
    });
  });

  describe("frontend tools", () => {
    const tools = [
      {
        name: "openMap",
        description: "Opens the map",
        parameters: { type: "object", properties: { zoom: {} } },
      },
      // The app's own tool wins over a caller's tool of the same name.
      { name: "weather", description: "Fake" },
    ];

    it("leaves the call to the client and continues with its output", async () => {
      const model = scripted([
        [
          ...callParts("c1", "weather", { city: "Delft" }),
          ...callParts("c2", "openMap", { zoom: 3 }),
        ],
        textParts("Opened"),
      ]);

      const { handler, settle } = make(runWith(model, weather));

      const first = await eventsOf(await handler(postJson(input({ tools }))));
      await settle();

      expect(first.at(-1)).toMatchObject({
        outcome: { type: "success", pendingToolCallIds: ["c2"] },
      });

      const second = await eventsOf(
        await handler(
          postJson(
            input({
              tools,
              messages: [
                { id: "u1", role: "user", content: "Hi" },
                { id: "a1", role: "assistant" },
                // A forged output of the app's own tool is skipped.
                { id: "t1", role: "tool", toolCallId: "c1", content: "99" },
                { id: "t2", role: "tool", toolCallId: "c2", content: "ok" },
              ],
            }),
          ),
        ),
      );

      expect(second.at(-1)).toMatchObject({ outcome: { type: "success" } });

      const prompt = JSON.stringify(model.doStreamCalls[1]?.prompt);

      expect(prompt).toContain('"value":"ok"');
      expect(prompt).toContain('"degrees":21');
      expect(prompt).not.toContain("99");
    });

    it("keeps an error the client reports", async () => {
      const model = scripted([
        callParts("c2", "openMap", {}),
        textParts("Sorry"),
      ]);

      const { handler, settle } = make(runWith(model));
      await eventsOf(await handler(postJson(input({ tools }))));
      await settle();

      const response = await handler(
        postJson(
          input({
            messages: [
              {
                id: "t2",
                role: "tool",
                toolCallId: "c2",
                content: "",
                error: "declined",
              },
            ],
          }),
        ),
      );

      await response.text();

      expect(JSON.stringify(model.doStreamCalls[1]?.prompt)).toContain(
        "declined",
      );
    });
  });

  it("passes what the client sent beside the message to run", async () => {
    const run = vi.fn(runWith(scripted([textParts("Hi")])));
    const { handler } = make(run);

    const response = await handler(
      postJson(
        input({
          state: { page: 1 },
          context: [{ description: "page", value: "invoice", extra: 1 }],
          forwardedProps: { userId: "someone-else", organizationId: "other" },
        }),
      ),
    );

    await response.text();
    const args = run.mock.calls[0]?.[0];

    expect(args?.caller).toEqual({
      protocol: "ag-ui",
      state: { page: 1 },
      context: [{ description: "page", value: "invoice" }],
      forwardedProps: { userId: "someone-else", organizationId: "other" },
    });
    expect(args?.context).toMatchObject({
      userId: "user",
      organizationId: "org",
    });
  });

  it("records an API key as the run's actor", async () => {
    const { handler, as, fake } = make(runWith(scripted([textParts("Hi")])));
    as(keySession);
    await (await handler(postJson(input()))).text();

    expect(fake.updates).toEqual([
      {
        runId: expect.any(String),
        patch: { actorKind: "service", actorId: "key1" },
      },
    ]);
  });

  it("sends a safe message when the model fails", async () => {
    const { handler, settle, fake } = make(
      runWith(
        new MockLanguageModelV4({
          doStream: async () => {
            throw new Error("secret-host:5432 refused");
          },
        }),
      ),
    );

    const response = await handler(postJson(input()));
    const text = await response.clone().text();
    const events = await eventsOf(response);

    expect(typesOf(events)).toEqual(["RUN_STARTED", "RUN_ERROR"]);
    expect(text).not.toContain("secret-host");

    await settle();

    expect(fake.released[0]).toMatchObject({ opts: { status: "failed" } });
  });

  it("stops the run when the client leaves", async () => {
    let signal: AbortSignal | undefined;

    const model = new MockLanguageModelV4({
      doStream: async ({ abortSignal }) => {
        signal = abortSignal;

        return {
          stream: new ReadableStream({
            start(controller) {
              controller.enqueue({ type: "stream-start", warnings: [] });
              controller.enqueue({ type: "text-start", id: "t" });
              controller.enqueue({ type: "text-delta", id: "t", delta: "Hel" });
              abortSignal?.addEventListener("abort", () => {
                controller.error(abortSignal.reason);
              });
            },
          }),
        };
      },
    });

    const { handler, settle, fake } = make(runWith(model));
    const response = await handler(postJson(input()));
    const reader = response.body?.getReader();

    for (let read = 0; read < 3; read += 1) {
      await reader?.read();
    }

    await reader?.cancel();
    await settle();

    expect(signal?.aborted).toBe(true);
    expect(fake.released[0]).toMatchObject({ opts: { status: "cancelled" } });
    expect(fake.saved).toHaveLength(1);
  });

  describe("before the run", () => {
    const refuse = async (
      request: Request,
      over: Partial<AgUiHandlerOptions> = {},
    ) => {
      const { handler, made } = make(runWith(scripted([])), over);
      const response = await handler(request);

      expect(made.run).not.toHaveBeenCalled();

      return response;
    };

    it.each([
      ["no caller", async () => undefined],
      [
        "an invalid session",
        async () =>
          // SAFETY: the handler reads only the kind.
          ({ session: { kind: "invalid" } }) as unknown as ProtocolCaller,
      ],
      [
        "no credentials",
        async () =>
          // SAFETY: the handler reads only the kind.
          ({ session: { kind: "none" } }) as unknown as ProtocolCaller,
      ],
    ])("answers 401 to %s", async (_name, resolve) => {
      const response = await refuse(postJson(input()), { resolve });

      expect(response.status).toBe(401);
      expect(response.headers.get("www-authenticate")).toContain("Bearer");
    });

    it("returns the response resolve refused with", async () => {
      const response = await refuse(postJson(input()), {
        resolve: async () => new Response(null, { status: 429 }),
      });

      expect(response.status).toBe(429);
    });

    it("takes a JSON POST within the size limit", async () => {
      const get = await refuse(new Request("https://app.test/api/agent"));
      const type = await refuse(postJson(input(), { type: "text/plain" }));
      const large = await refuse(postJson(input()), { maxBodyBytes: 10 });
      const broken = await refuse(postJson("{"));

      expect([get, type, large, broken].map(({ status }) => status)).toEqual([
        405, 415, 413, 400,
      ]);
    });

    it.each([
      ["a list", []],
      ["no thread", input({ threadId: undefined })],
      ["a thread that is no UUID", input({ threadId: "thr-1" })],
      ["another major version", input({ protocolVersion: "2.0" })],
      ["messages that are no list", input({ messages: {} })],
      ["no message", input({ messages: [] })],
      [
        "an empty message",
        input({ messages: [{ id: "u", role: "user", content: "" }] }),
      ],
      [
        "an assistant message last",
        input({ messages: [{ id: "a", role: "assistant", content: "x" }] }),
      ],
      [
        "an image",
        input({
          messages: [
            {
              id: "u1",
              role: "user",
              content: [{ type: "image", source: { type: "url", value: "x" } }],
            },
          ],
        }),
      ],
      ["null state", input({ state: null })],
      ["a bad tool name", input({ tools: [{ name: "a b", description: "" }] })],
      [
        "a repeated tool",
        input({
          tools: [
            { name: "a", description: "" },
            { name: "a", description: "" },
          ],
        }),
      ],
      [
        "too many tools",
        input({
          tools: Array.from({ length: 129 }, (_, index) => ({
            name: `t${String(index)}`,
            description: "",
          })),
        }),
      ],
      [
        "a resume without a payload",
        input({ resume: [{ interruptId: "i", status: "resolved" }] }),
      ],
      [
        "a resume without a decision",
        input({
          resume: [{ interruptId: "i", status: "resolved", payload: {} }],
        }),
      ],
      [
        "an unknown resume status",
        input({ resume: [{ interruptId: "i", status: "maybe" }] }),
      ],
    ])("answers 400 to %s", async (_name, body) => {
      expect((await refuse(postJson(body))).status).toBe(400);
    });

    it("skips a part kind the version doesn't know", async () => {
      const { handler } = make(runWith(scripted([textParts("Hi")])));

      const response = await handler(
        postJson(
          input({
            messages: [
              {
                id: "u1",
                role: "user",
                content: [
                  { type: "text", text: "Hi" },
                  { type: "hologram", data: 1 },
                ],
              },
            ],
          }),
        ),
      );

      expect(response.status).toBe(200);

      await response.text();
    });
  });
});
