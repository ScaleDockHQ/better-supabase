import type { ActionEvent } from "chat";

import { describe, expect, it, vi } from "vitest";

import type { StopActionChat } from "../../src/chat-sdk/stop.ts";

import { INBOX_STOP_ACTION, stopOnAction } from "../../src/chat-sdk/stop.ts";

type Handler = (event: ActionEvent) => void | Promise<void>;

function fakeChat(): StopActionChat & {
  readonly press: (actionId: string, threadId: string) => Promise<void>;
  readonly abortTurn: ReturnType<typeof vi.fn<(id: string) => Promise<void>>>;
} {
  const handlers: { ids: readonly string[]; handler: Handler }[] = [];
  const abortTurn = vi.fn(async (_threadId: string) => undefined);

  return {
    abortTurn,
    onAction: (ids, handler) => {
      handlers.push({ ids: typeof ids === "string" ? [ids] : ids, handler });
    },
    press: async (actionId, threadId) => {
      for (const { ids, handler } of handlers) {
        if (ids.includes(actionId)) {
          // SAFETY: the handler reads only the ids of the event.
          await handler({ actionId, threadId } as ActionEvent);
        }
      }
    },
  };
}

describe("stopOnAction", () => {
  it("stops the thread's turn when its stop button is pressed", async () => {
    const chat = fakeChat();
    const order: string[] = [];

    chat.abortTurn.mockImplementation(async () => {
      order.push("abortTurn");
    });

    const stop = vi.fn(async (threadId: string) => {
      order.push(`stop ${threadId}`);
    });

    stopOnAction(chat, { stop });

    await chat.press(INBOX_STOP_ACTION, "whatsapp:1:2");

    expect(INBOX_STOP_ACTION).toBe("chat:stop");
    expect(chat.abortTurn).toHaveBeenCalledExactlyOnceWith("whatsapp:1:2");
    expect(stop).toHaveBeenCalledExactlyOnceWith(
      "whatsapp:1:2",
      expect.objectContaining({ actionId: "chat:stop" }),
    );
    expect(order).toEqual(["abortTurn", "stop whatsapp:1:2"]);
  });

  it("leaves other actions to the bot's own handlers", async () => {
    const chat = fakeChat();
    const stop = vi.fn();

    stopOnAction(chat, { stop });

    await chat.press("approve", "t1");

    expect(stop).not.toHaveBeenCalled();
    expect(chat.abortTurn).not.toHaveBeenCalled();
  });

  it("listens for the action ids it is given", async () => {
    const chat = fakeChat();
    const stop = vi.fn();

    stopOnAction(chat, { stop, actionId: ["stop", "cancel"] });

    await chat.press("cancel", "t1");
    await chat.press(INBOX_STOP_ACTION, "t1");

    expect(stop).toHaveBeenCalledExactlyOnceWith("t1", expect.anything());
  });

  it("still stops the durable turn when the in-process abort fails", async () => {
    const chat = fakeChat();
    const stop = vi.fn();

    chat.abortTurn.mockRejectedValueOnce(new Error("the state is away"));
    stopOnAction(chat, { stop });

    await expect(chat.press(INBOX_STOP_ACTION, "t1")).rejects.toThrow(
      "the state is away",
    );

    expect(stop).toHaveBeenCalledExactlyOnceWith("t1", expect.anything());
  });
});
