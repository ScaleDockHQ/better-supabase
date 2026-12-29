import { describe, expect, it, vi } from "vitest";

import type {
  HarnessRouteAgent,
  SteeringLog,
} from "../../../src/ai-sdk/agents/harness.ts";
import type { AiHarnessSessions } from "../../../src/blocks/ai-chat/durable.ts";

import {
  chatSteering,
  harnessRoute,
} from "../../../src/ai-sdk/agents/harness.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult, ok } from "../../../src/core/result.ts";

interface Fakes {
  readonly sessions: AiHarnessSessions;
  readonly agent: HarnessRouteAgent;
  readonly calls: unknown[][];
  readonly row: () => { resumeState?: unknown; status: string } | undefined;
}

function fakes(
  options: {
    lock?: boolean;
    stored?: unknown;
    status?: string;
    finish?: Promise<unknown>;
    steerFails?: boolean;
    createFails?: boolean;
  } = {},
): Fakes {
  const calls: unknown[][] = [];

  let row: { resumeState?: unknown; status: string } | undefined =
    options.stored === undefined
      ? undefined
      : { resumeState: options.stored, status: options.status ?? "idle" };

  const sessions = {
    load: () => AsyncResult.ok(row),
    lock: () => AsyncResult.ok(options.lock ?? true),
    unlock: () => {
      calls.push(["unlock"]);

      return AsyncResult.ok(true);
    },
    upsert: ({
      patch,
    }: {
      patch: { resumeState?: unknown; status?: string };
    }) => {
      calls.push(["upsert", patch]);
      row = {
        ...row,
        ...("resumeState" in patch ? { resumeState: patch.resumeState } : {}),
        status: patch.status ?? row?.status ?? "active",
      };

      return AsyncResult.ok({});
    },
  } as unknown as AiHarnessSessions;

  const result = {
    toUIMessageStreamResponse: () => new Response("stream"),
    finishReason:
      options.finish ??
      new Promise((resolve) => {
        setTimeout(resolve, 10);
      }),
  };

  const agent: HarnessRouteAgent = {
    id: "coder",
    harnessId: "claude-code",
    isDurable: () => true,
    createSession: async (input) => {
      calls.push(["createSession", input]);

      if (options.createFails) {
        throw new Error("run not found");
      }

      return {
        sessionId: input.sessionId ?? "generated",
        sandboxId: input.sandboxId ?? "sbx",
        runId: input.runId ?? "wrun_1",
      };
    },
    stream: async ({ session, prompt }) => {
      calls.push(["stream", session.runId, prompt]);

      return result;
    },
    readStream: async ({ session }) => {
      calls.push(["readStream", session.runId]);

      return result;
    },
    steer: async ({ session, prompt }) => {
      calls.push(["steer", session.runId, prompt]);

      if (options.steerFails) {
        throw new Error("no open turn");
      }

      return { submissionId: "sub_1" };
    },
    cancel: async ({ session }) => {
      calls.push(["cancel", session.runId]);

      return { submissionId: "sub_2" };
    },
  };

  return { sessions, agent, calls, row: () => row };
}

const STORED = { v: 2, sessionId: "s1", sandboxId: "chat-c1", runId: "wrun_9" };

const post = (body: unknown) =>
  new Request("https://x.test/turn", {
    method: "POST",
    body: JSON.stringify(body),
  });

const DOWN = dbError("network", "down");

/** The fakes with `load` failing, `upsert` failing, or both. */
function failing(f: Fakes, fail: { load?: boolean; upsert?: boolean }): Fakes {
  return {
    ...f,
    sessions: {
      ...f.sessions,
      ...(fail.load ? { load: () => AsyncResult.err(DOWN) } : {}),
      ...(fail.upsert ? { upsert: () => AsyncResult.err(DOWN) } : {}),
    },
  };
}

function route(f: Fakes, extra: { steering?: SteeringLog } = {}) {
  return harnessRoute({
    agent: f.agent,
    sessions: f.sessions,
    sandboxId: (_context, chatId) => `chat-${chatId}`,
    authorize: async () => undefined,
    ...extra,
  });
}

describe("harnessRoute", () => {
  it("refuses an agent that is not durable", () => {
    const f = fakes();

    expect(() =>
      harnessRoute({
        agent: { ...f.agent, isDurable: () => false },
        sessions: f.sessions,
        sandboxId: () => "sbx",
        authorize: async () => undefined,
      }),
    ).toThrow(/durable HarnessAgent/);
  });

  it("creates the session on the first turn and stores its ids", async () => {
    const f = fakes();
    const pending: Promise<unknown>[] = [];

    const response = await route(f).respond(
      post({ chatId: "c1", prompt: "hi" }),
      { userId: "u", waitUntil: (promise) => pending.push(promise) },
    );

    expect(response.status).toBe(200);

    await Promise.all(pending);

    const created = f.calls.find(([name]) => name === "createSession");

    expect(created?.[1]).toMatchObject({ sandboxId: "chat-c1" });
    expect(f.row()?.resumeState).toMatchObject({
      v: 2,
      sandboxId: "chat-c1",
      runId: "wrun_1",
    });
    expect(f.row()?.status).toBe("idle");
    expect(f.calls.at(-1)).toEqual(["unlock"]);
  });

  it("ends the turn without waitUntil: the session goes idle and the lock is released", async () => {
    const f = fakes();

    const response = await route(f).respond(
      post({ chatId: "c1", prompt: "hi" }),
      { userId: "u" },
    );

    expect(response.status).toBe(200);

    await vi.waitFor(() => {
      expect(f.calls.at(-1)).toEqual(["unlock"]);
    });

    expect(f.row()?.status).toBe("idle");
  });

  it("restores a stored session by its run", async () => {
    const f = fakes({ stored: STORED });
    const pending: Promise<unknown>[] = [];

    await route(f).respond(post({ chatId: "c1", prompt: "next" }), {
      userId: "u",
      waitUntil: (promise) => pending.push(promise),
    });
    await Promise.all(pending);

    expect(f.calls).toContainEqual([
      "createSession",
      { sessionId: "s1", sandboxId: "chat-c1", runId: "wrun_9" },
    ]);
    expect(f.calls).toContainEqual(["stream", "wrun_9", "next"]);
  });

  it("answers 409 for a chat with a turn in progress", async () => {
    const f = fakes({ lock: false });

    const response = await route(f).respond(
      post({ chatId: "c1", prompt: "hi" }),
      { userId: "u" },
    );

    expect(response.status).toBe(409);
    expect(f.calls).toEqual([]);
  });

  it("answers 400 for a body without a chatId and a prompt", async () => {
    const f = fakes();
    const handler = route(f);

    expect((await handler.respond(post([1]), { userId: "u" })).status).toBe(
      400,
    );
    expect(
      (await handler.respond(post({ chatId: "c1" }), { userId: "u" })).status,
    ).toBe(400);
  });

  it("does not start for a caller the access check refuses", async () => {
    const f = fakes();

    const handler = harnessRoute({
      agent: f.agent,
      sessions: f.sessions,
      sandboxId: () => "sbx",
      authorize: async () => dbError("forbidden", "Not your chat."),
    });

    const response = await handler.respond(
      post({ chatId: "c1", prompt: "hi" }),
      { userId: "u" },
    );

    expect(response.status).toBe(403);
    expect(f.calls).toEqual([]);
  });

  it("unlocks and answers an error when the session can't be restored", async () => {
    const f = fakes({ stored: STORED, createFails: true });

    const response = await route(f).respond(
      post({ chatId: "c1", prompt: "hi" }),
      { userId: "u" },
    );

    expect(response.status).toBeGreaterThanOrEqual(500);
    expect(f.calls.at(-1)).toEqual(["unlock"]);
  });

  it("unlocks and answers an error when the session can't be loaded", async () => {
    const f = failing(fakes({ stored: STORED }), { load: true });

    const response = await route(f).respond(
      post({ chatId: "c1", prompt: "hi" }),
      { userId: "u" },
    );

    expect(response.status).toBeGreaterThanOrEqual(500);
    expect(f.calls.at(-1)).toEqual(["unlock"]);
    expect(f.calls).not.toContainEqual(expect.arrayContaining(["stream"]));
  });

  it("unlocks and answers an error when a new session can't be saved", async () => {
    const f = failing(fakes(), { upsert: true });

    const response = await route(f).respond(
      post({ chatId: "c1", prompt: "hi" }),
      { userId: "u" },
    );

    expect(response.status).toBeGreaterThanOrEqual(500);
    expect(f.calls.at(-1)).toEqual(["unlock"]);
  });

  it("reports a status it can't save and still streams the turn", async () => {
    const f = failing(fakes({ stored: STORED, finish: Promise.resolve() }), {
      upsert: true,
    });

    const errors: unknown[] = [];
    const pending: Promise<unknown>[] = [];

    const response = await harnessRoute({
      agent: f.agent,
      sessions: f.sessions,
      sandboxId: () => "sbx",
      authorize: async () => undefined,
      onError: (error) => errors.push(error),
    }).respond(post({ chatId: "c1", prompt: "hi" }), {
      userId: "u",
      waitUntil: (promise) => pending.push(promise),
    });

    await Promise.all(pending);

    expect(response.status).toBe(200);
    expect(errors).toEqual([DOWN, DOWN]);
    expect(f.calls.at(-1)).toEqual(["unlock"]);
  });

  it("answers with the error when locking fails", async () => {
    const f = fakes();

    const handler = harnessRoute({
      agent: f.agent,
      sessions: {
        ...f.sessions,
        lock: () => AsyncResult.err(dbError("network", "down")),
      },
      sandboxId: () => "sbx",
      authorize: async () => undefined,
    });

    const response = await handler.respond(
      post({ chatId: "c1", prompt: "hi" }),
      { userId: "u" },
    );

    expect(response.status).toBeGreaterThanOrEqual(500);
  });
});

describe("harnessRoute.reconnect", () => {
  it("reads the running turn's stream", async () => {
    const f = fakes({ stored: STORED, status: "active" });

    const response = await route(f).reconnect(
      new Request("https://x.test/c1/stream"),
      { userId: "u" },
      "c1",
    );

    expect(response.status).toBe(200);
    expect(f.calls).toContainEqual(["readStream", "wrun_9"]);
  });

  it("answers 204 without a running turn", async () => {
    const idle = fakes({ stored: STORED, status: "idle" });
    const none = fakes();

    for (const f of [idle, none]) {
      const response = await route(f).reconnect(
        new Request("https://x.test/c1/stream"),
        { userId: "u" },
        "c1",
      );

      expect(response.status).toBe(204);
    }
  });

  it("answers the refusal of authorize", async () => {
    const f = fakes({ stored: STORED, status: "active" });

    const response = await harnessRoute({
      agent: f.agent,
      sessions: f.sessions,
      sandboxId: () => "sbx",
      authorize: async () => dbError("forbidden", "Not your chat."),
    }).reconnect(
      new Request("https://x.test/c1/stream"),
      { userId: "u" },
      "c1",
    );

    expect(response.status).toBe(403);
    expect(f.calls).toEqual([]);
  });

  it("answers an error when the session can't be loaded or restored", async () => {
    for (const f of [
      failing(fakes({ stored: STORED, status: "active" }), { load: true }),
      fakes({ stored: STORED, status: "active", createFails: true }),
    ]) {
      const response = await route(f).reconnect(
        new Request("https://x.test/c1/stream"),
        { userId: "u" },
        "c1",
      );

      expect(response.status).toBeGreaterThanOrEqual(500);
    }
  });
});

describe("harnessRoute.steer", () => {
  it("steers the running turn and records the message", async () => {
    const f = fakes({ stored: STORED, status: "active" });
    const recorded: unknown[] = [];

    const response = await route(f, {
      steering: {
        record: async (input) => {
          recorded.push(input);

          return ok(undefined);
        },
      },
    }).steer(post({ chatId: "c1", messageId: "m2", text: "use pnpm" }), {
      userId: "u",
    });

    expect(response.status).toBe(202);
    expect(await response.json()).toEqual({ submissionId: "sub_1" });
    expect(f.calls).toContainEqual(["steer", "wrun_9", "use pnpm"]);
    expect(recorded).toEqual([
      { chatId: "c1", messageId: "m2", text: "use pnpm" },
    ]);
  });

  it("answers 409 when no turn is open, and records nothing", async () => {
    const recorded: unknown[] = [];

    const steering: SteeringLog = {
      record: async (input) => {
        recorded.push(input);

        return ok(undefined);
      },
    };

    for (const f of [fakes(), fakes({ stored: STORED, steerFails: true })]) {
      const response = await route(f, { steering }).steer(
        post({ chatId: "c1", messageId: "m2", text: "x" }),
        { userId: "u" },
      );

      expect(response.status).toBe(409);
    }

    expect(recorded).toEqual([]);
  });

  it("answers an error when the session can't be loaded", async () => {
    const f = failing(fakes({ stored: STORED }), { load: true });

    const response = await route(f).steer(
      post({ chatId: "c1", messageId: "m2", text: "x" }),
      { userId: "u" },
    );

    expect(response.status).toBeGreaterThanOrEqual(500);
    expect(f.calls).toEqual([]);
  });

  it("reports a steering message it can't record and still answers 202", async () => {
    const f = fakes({ stored: STORED, status: "active" });
    const errors: unknown[] = [];

    const response = await harnessRoute({
      agent: f.agent,
      sessions: f.sessions,
      sandboxId: () => "sbx",
      authorize: async () => undefined,
      steering: { record: async () => AsyncResult.err(DOWN) },
      onError: (error) => errors.push(error),
    }).steer(post({ chatId: "c1", messageId: "m2", text: "x" }), {
      userId: "u",
    });

    expect(response.status).toBe(202);
    expect(errors).toEqual([DOWN]);
  });

  it("answers 400 without a messageId", async () => {
    const response = await route(fakes({ stored: STORED })).steer(
      post({ chatId: "c1", text: "x" }),
      { userId: "u" },
    );

    expect(response.status).toBe(400);
  });
});

describe("harnessRoute.cancel", () => {
  it("cancels the running turn", async () => {
    const f = fakes({ stored: STORED, status: "active" });

    const response = await route(f).cancel(post({ chatId: "c1" }), {
      userId: "u",
    });

    expect(response.status).toBe(202);
    expect(f.calls).toContainEqual(["cancel", "wrun_9"]);
  });

  it("answers 409 for a chat without a session", async () => {
    const response = await route(fakes()).cancel(post({ chatId: "c1" }), {
      userId: "u",
    });

    expect(response.status).toBe(409);
  });

  it("answers an error when the session can't be loaded", async () => {
    const f = failing(fakes({ stored: STORED }), { load: true });

    const response = await route(f).cancel(post({ chatId: "c1" }), {
      userId: "u",
    });

    expect(response.status).toBeGreaterThanOrEqual(500);
  });

  it("answers 400 without a chatId", async () => {
    const response = await route(fakes({ stored: STORED })).cancel(post({}), {
      userId: "u",
    });

    expect(response.status).toBe(400);
  });
});

describe("chatSteering", () => {
  it("stores a steering message as a user message on the chat", async () => {
    const appended: unknown[] = [];

    const chat = {
      messages: {
        appendUser: (input: unknown) => {
          appended.push(input);

          return AsyncResult.ok({});
        },
      },
    } as never;

    const recorded = await chatSteering(chat).record({
      chatId: "c1",
      messageId: "m2",
      text: "use pnpm",
    });

    expect(recorded.ok).toBe(true);
    expect(appended).toEqual([
      {
        chatId: "c1",
        message: {
          id: "m2",
          role: "user",
          parts: [{ type: "text", text: "use pnpm" }],
          metadata: { steering: true },
        },
      },
    ]);
  });
});
