import { describe, expect, it, vi } from "vitest";

import type { TurnStore } from "../../src/ai-sdk/turn-store.ts";

import { createInbox } from "../../src/blocks/inbox/index.ts";
import {
  InboxTurnApprovalsError,
  inboxTurnStore,
} from "../../src/chat-sdk/turn-store.ts";
import { dbError, DbException } from "../../src/core/errors.ts";
import {
  conversationRow,
  fakeTransport,
  messageRow,
} from "../blocks/inbox/fixtures.ts";

interface Part {
  readonly type: string;
  readonly text?: string;
}

const answer = (text: string, id = "msg_1") => ({
  id,
  role: "assistant",
  parts: [{ type: "text", text }] satisfies Part[],
});

/** An inbox whose conversation `c1` keeps one active stream and its messages. */
function setup(active: string | null = null) {
  let stream = active;
  const messages = new Map<string, { id: string; body: string }>();

  const { transport, call } = fakeTransport({
    get_conversation: () => ({ ...conversationRow, active_stream_id: stream }),
    set_active_stream: (args: { stream_id: string | null }) => {
      if (
        args.stream_id !== null &&
        stream !== null &&
        stream !== args.stream_id
      ) {
        throw new DbException(
          dbError("conflict", "another stream is active in this conversation", {
            hint: "INBOX_STREAM_ACTIVE",
          }),
        );
      }

      stream = args.stream_id;

      return { ...conversationRow, active_stream_id: stream };
    },
    send_inbox_message: (args: {
      input: { body: string; external_id: string };
    }) => {
      const key = args.input.external_id;

      const stored = messages.get(key) ?? {
        id: `m${messages.size + 1}`,
        body: args.input.body,
      };

      messages.set(key, stored);

      return {
        ...messageRow,
        id: stored.id,
        body: stored.body,
        external_id: key,
        author_type: "bot",
        direction: "outbound",
      };
    },
    edit_inbox_message: (args: { message: string; body: string }) => {
      for (const stored of messages.values()) {
        if (stored.id === args.message) {
          stored.body = args.body;
        }
      }

      return { ...messageRow, id: args.message, body: args.body };
    },
  });

  const calls = (fn: string) =>
    call.mock.calls.filter(([, name]) => name === fn).map(([, , args]) => args);

  return {
    inbox: createInbox({ transport }),
    calls,
    messages,
    active: () => stream,
  };
}

describe("inboxTurnStore", () => {
  it("implements version 1 of the turn store contract", () => {
    const store: TurnStore = inboxTurnStore({ inbox: setup().inbox });

    expect(store.apiVersion).toBe(1);
  });

  it("claims the conversation for the turn's stream", async () => {
    const { inbox, active } = setup();
    const store = inboxTurnStore({ inbox });

    await expect(
      store.claim({ threadId: "c1", streamId: "s1" }),
    ).resolves.toEqual({ claimed: true, streamId: "s1" });

    expect(active()).toBe("s1");
  });

  it("claims again for the stream that already holds the conversation", async () => {
    const { inbox } = setup("s1");
    const store = inboxTurnStore({ inbox });

    await expect(
      store.claim({ threadId: "c1", streamId: "s1" }),
    ).resolves.toEqual({ claimed: true, streamId: "s1" });
  });

  it("answers who holds the conversation when another turn does", async () => {
    const { inbox, active } = setup("s0");
    const store = inboxTurnStore({ inbox });

    await expect(
      store.claim({ threadId: "c1", streamId: "s1" }),
    ).resolves.toEqual({ claimed: false, streamId: "s0" });

    expect(active()).toBe("s0");
  });

  it("rejects with an inbox error that is not a held conversation", async () => {
    const { transport } = fakeTransport({
      set_active_stream: () => {
        throw new DbException(dbError("forbidden", "not allowed"));
      },
    });

    const store = inboxTurnStore({ inbox: createInbox({ transport }) });

    await expect(
      store.claim({ threadId: "c1", streamId: "s1" }),
    ).rejects.toThrow("not allowed");
  });

  it("reads the conversation of an inbox thread id", async () => {
    const { inbox, calls } = setup();
    const store = inboxTurnStore({ inbox });

    await store.claim({ threadId: "inbox:i1:c1", streamId: "s1" });

    expect(calls("set_active_stream")).toEqual([
      { conversation: "c1", stream_id: "s1" },
    ]);
  });

  it("posts the answer as the bot, once per message id", async () => {
    const { inbox, calls } = setup();
    const store = inboxTurnStore({ inbox, userName: "helper" });

    const save = {
      threadId: "c1",
      message: answer("We open at nine."),
      parentId: null,
      status: "complete" as const,
    };

    await store.save(save);
    await store.save(save);

    expect(calls("send_inbox_message")).toHaveLength(2);
    expect(calls("send_inbox_message")[0]).toMatchObject({
      conversation: "c1",
      input: {
        body: "We open at nine.",
        format: "markdown",
        author_type: "bot",
        external_id: "turn:msg_1",
        metadata: { author_name: "helper", ai_generated: true },
      },
    });
    expect(calls("edit_inbox_message")).toEqual([]);
  });

  it("replaces the answer when a later pass saves more under the same id", async () => {
    const { inbox, calls, messages } = setup();
    const store = inboxTurnStore({ inbox });

    const save = (text: string) =>
      store.save({
        threadId: "c1",
        message: answer(text),
        parentId: null,
        status: "complete",
      });

    await save("Let me check.");
    await save("Let me check. Your order ships today.");

    expect(calls("edit_inbox_message")).toEqual([
      { message: "m1", body: "Let me check. Your order ships today." },
    ]);
    expect([...messages.values()]).toEqual([
      { id: "m1", body: "Let me check. Your order ships today." },
    ]);
  });

  it("posts nothing while the answer has no text", async () => {
    const { inbox, calls } = setup();
    const store = inboxTurnStore({ inbox });

    await store.save({
      threadId: "c1",
      message: { id: "msg_1", parts: [{ type: "tool-call" }] },
      parentId: null,
      status: "complete",
    });

    expect(calls("send_inbox_message")).toEqual([]);
  });

  it("marks an answer that was stopped or failed, and keeps its text", async () => {
    const { inbox, calls } = setup();
    const store = inboxTurnStore({ inbox });

    await store.save({
      threadId: "c1",
      message: answer("We open at"),
      parentId: null,
      status: "aborted",
    });

    expect(calls("send_inbox_message")[0]).toMatchObject({
      input: { body: "We open at", metadata: { turn_status: "aborted" } },
    });
  });

  it("lets the app decide what a saved answer posts", async () => {
    const { inbox, calls } = setup();

    const store = inboxTurnStore<{ id: string; text: string; final: boolean }>({
      inbox,
      message: (message, input) =>
        message.final && input.status === "complete"
          ? { id: message.id, body: message.text, format: "text" }
          : undefined,
    });

    const save = (final: boolean) =>
      store.save({
        threadId: "c1",
        message: { id: "a1", text: "Done.", final },
        parentId: null,
        status: "complete",
      });

    await save(false);

    expect(calls("send_inbox_message")).toEqual([]);

    await save(true);

    expect(calls("send_inbox_message")[0]).toMatchObject({
      input: { body: "Done.", format: "text", external_id: "turn:a1" },
    });
  });

  it("releases the conversation only for the stream that holds it", async () => {
    const { inbox, active, calls } = setup("s1");
    const onRelease = vi.fn();
    const store = inboxTurnStore({ inbox, onRelease });

    await store.release({ threadId: "c1", streamId: "s0", status: "failed" });

    expect(active()).toBe("s1");

    const release = {
      threadId: "c1",
      streamId: "s1",
      status: "completed" as const,
    };

    await store.release(release);
    await store.release(release);

    expect(active()).toBeNull();
    expect(calls("set_active_stream")).toEqual([
      { conversation: "c1", stream_id: null },
    ]);
    expect(onRelease).toHaveBeenCalledTimes(3);
    expect(onRelease).toHaveBeenLastCalledWith(release);
  });

  it("refuses approvals it has nowhere to keep, with a typed error", async () => {
    const store = inboxTurnStore({ inbox: setup().inbox });

    const request = {
      approvalId: "a1",
      toolCallId: "call_1",
      toolName: "refund",
      input: {},
    };

    const failure = await store
      .requestApprovals({
        threadId: "c1",
        messageId: "msg_1",
        requests: [request],
      })
      .catch((error: unknown) => error);

    expect(failure).toBeInstanceOf(InboxTurnApprovalsError);
    expect(failure).toMatchObject({ code: "INBOX_TURN_APPROVALS_UNSUPPORTED" });

    await expect(
      store.requestApprovals({
        threadId: "c1",
        messageId: "msg_1",
        requests: [],
      }),
    ).resolves.toBeUndefined();

    await expect(
      store.decisions({ threadId: "c1", approvalIds: [] }),
    ).resolves.toEqual([]);

    await expect(
      store.expireApprovals({
        threadId: "c1",
        approvalIds: [],
        reason: "stopped",
      }),
    ).resolves.toEqual([]);
  });

  it("hands approvals to the store it is given", async () => {
    const decision = { approvalId: "a1", approved: true };

    const approvals = {
      requestApprovals: vi.fn(async () => undefined),
      decisions: vi.fn(async () => [decision]),
      expireApprovals: vi.fn(async () => [decision]),
    };

    const store = inboxTurnStore({ inbox: setup().inbox, approvals });

    const requests = {
      threadId: "inbox:i1:c1",
      messageId: "msg_1",
      requests: [
        {
          approvalId: "a1",
          toolCallId: "call_1",
          toolName: "refund",
          input: {},
        },
      ],
    };

    await store.requestApprovals(requests);

    expect(approvals.requestApprovals).toHaveBeenCalledWith(requests);

    await expect(
      store.decisions({ threadId: "c1", approvalIds: ["a1"] }),
    ).resolves.toEqual([decision]);

    await expect(
      store.expireApprovals({
        threadId: "c1",
        approvalIds: ["a1"],
        reason: "expired",
      }),
    ).resolves.toEqual([decision]);
  });
});
