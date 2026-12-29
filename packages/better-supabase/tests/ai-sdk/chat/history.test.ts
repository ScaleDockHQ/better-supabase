import type { ModelMessage, UIMessage } from "ai";

import { convertToModelMessages, isSummaryMessage } from "ai";
import { describe, expect, it, vi } from "vitest";

import type {
  AiChat,
  AiChatRecord,
  AiChatSummary,
} from "../../../src/blocks/ai-chat/index.ts";

import {
  afterSummary,
  summarizedHistory,
  withSummary,
} from "../../../src/ai-sdk/chat/index.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../../src/core/result.ts";
import {
  expectStablePromptPrefix,
  promptPrefixDifference,
} from "../../../src/testing/index.ts";

function message(index: number): UIMessage {
  return {
    id: `m${index}`,
    role: index % 2 === 0 ? "user" : "assistant",
    parts: [{ type: "text", text: `Message ${index}` }],
  };
}

const history = (length: number): UIMessage[] =>
  Array.from({ length }, (_, index) => message(index));

/** A chat store that keeps the summary the way the block's table does. */
function fakeChats(fail = false) {
  let summary: AiChatSummary | undefined;

  const setSummary = vi.fn(
    (input: { chatId: string; summary: string; throughMessageId: string }) =>
      AsyncResult.from(async () => {
        if (fail) {
          return err(dbError("network", "offline"));
        }

        summary = {
          text: input.summary,
          throughMessageId: input.throughMessageId,
        };

        return ok(true);
      }),
  );

  return {
    // SAFETY: the history helpers call `chats.setSummary` only.
    chats: { chats: { setSummary } } as unknown as Pick<AiChat, "chats">,
    setSummary,
    // SAFETY: the history helpers read `id` and `summary` only.
    chat: (): AiChatRecord => ({ id: "c1", summary }) as AiChatRecord,
  };
}

const options = {
  afterMessages: 6,
  keep: 2,
  summarize: vi.fn(
    async (input: { messages: UIMessage[]; previous: string | undefined }) =>
      `${input.previous ?? "start"}+${input.messages.length}`,
  ),
};

describe("afterSummary", () => {
  it("returns the messages that follow the summary", () => {
    const summary = { text: "Earlier.", throughMessageId: "m3" };

    expect(afterSummary(history(6), summary)).toEqual({
      uiMessages: [message(4), message(5)],
      summary,
    });
  });

  it("ignores a summary of another branch", () => {
    const summary = { text: "Earlier.", throughMessageId: "other" };

    expect(afterSummary(history(4), summary)).toEqual({
      uiMessages: history(4),
      summary: undefined,
    });
  });

  it("keeps the history whole without a summary", () => {
    expect(afterSummary(history(2), undefined).uiMessages).toEqual(history(2));
  });
});

describe("summarizedHistory", () => {
  it("leaves a history under the threshold as it is", async () => {
    const store = fakeChats();
    const onError = vi.fn();

    const result = await summarizedHistory(
      store.chats,
      store.chat(),
      history(6),
      options,
      onError,
    );

    expect(result).toEqual({ uiMessages: history(6), summary: undefined });
    expect(store.setSummary).not.toHaveBeenCalled();
  });

  it("summarizes the older part once the threshold is passed and stores it", async () => {
    const store = fakeChats();

    const result = await summarizedHistory(
      store.chats,
      store.chat(),
      history(7),
      options,
      vi.fn(),
    );

    // Two messages stay, and one more so the kept part starts with the user.
    expect(result.uiMessages).toEqual([message(4), message(5), message(6)]);
    expect(result.summary).toEqual({ text: "start+4", throughMessageId: "m3" });
    expect(store.setSummary).toHaveBeenCalledWith({
      chatId: "c1",
      summary: "start+4",
      throughMessageId: "m3",
    });
  });

  it("starts the kept part with a user message", async () => {
    const store = fakeChats();

    const result = await summarizedHistory(
      store.chats,
      store.chat(),
      history(8),
      options,
      vi.fn(),
    );

    expect(result.uiMessages[0]?.role).toBe("user");
    expect(result.uiMessages).toEqual([message(6), message(7)]);
  });

  it("folds the stored summary into the next one", async () => {
    const store = fakeChats();

    await summarizedHistory(
      store.chats,
      store.chat(),
      history(7),
      options,
      vi.fn(),
    );

    const later = await summarizedHistory(
      store.chats,
      store.chat(),
      history(15),
      options,
      vi.fn(),
    );

    expect(later.summary).toEqual({
      text: "start+4+8",
      throughMessageId: "m11",
    });
    expect(later.uiMessages).toEqual([message(12), message(13), message(14)]);
  });

  it("keeps the history and reports a summary that can't be stored", async () => {
    const store = fakeChats(true);
    const onError = vi.fn();

    const result = await summarizedHistory(
      store.chats,
      store.chat(),
      history(7),
      options,
      onError,
    );

    expect(result).toEqual({ uiMessages: history(7), summary: undefined });
    expect(onError).toHaveBeenCalledWith(
      expect.objectContaining({ kind: "network" }),
    );
  });

  it("keeps the history and reports a summarize that throws", async () => {
    const store = fakeChats();
    const onError = vi.fn();
    const cause = new Error("model down");

    const result = await summarizedHistory(
      store.chats,
      store.chat(),
      history(7),
      { ...options, summarize: () => Promise.reject(cause) },
      onError,
    );

    expect(result.uiMessages).toHaveLength(7);
    expect(onError).toHaveBeenCalledWith(cause);
    expect(store.setSummary).not.toHaveBeenCalled();
  });

  it("applies the stored summary without the option", async () => {
    const store = fakeChats();

    await summarizedHistory(
      store.chats,
      store.chat(),
      history(7),
      options,
      vi.fn(),
    );

    const plain = await summarizedHistory(
      store.chats,
      store.chat(),
      history(9),
      undefined,
      vi.fn(),
    );

    expect(plain.uiMessages).toEqual(history(9).slice(4));
    expect(plain.summary?.text).toBe("start+4");
  });
});

describe("withSummary", () => {
  it("puts the summary before the history as a summary message", () => {
    const messages: ModelMessage[] = [{ role: "user", content: "Hi" }];

    const prompt = withSummary(messages, {
      text: "Earlier.",
      throughMessageId: "m1",
    });

    expect(prompt).toHaveLength(2);
    expect(isSummaryMessage(prompt[0]!)).toBe(true);
    expect(JSON.stringify(prompt[0])).toContain(
      "<conversation-summary>\\nEarlier.\\n</conversation-summary>",
    );
    expect(withSummary(messages, undefined)).toBe(messages);
  });
});

describe("prompt byte stability", () => {
  /** The model messages of the turn that follows `length` stored messages. */
  async function promptOf(
    store: ReturnType<typeof fakeChats>,
    length: number,
  ): Promise<ModelMessage[]> {
    const turn = await summarizedHistory(
      store.chats,
      store.chat(),
      history(length),
      { ...options, afterMessages: 8 },
      vi.fn(),
    );

    return withSummary(
      await convertToModelMessages(turn.uiMessages),
      turn.summary,
    );
  }

  it("keeps every turn's prompt as the start of the next between thresholds", async () => {
    const store = fakeChats();
    const prompts: ModelMessage[][] = [];

    for (const length of [1, 3, 5, 7, 9, 11, 13, 15]) {
      prompts.push(await promptOf(store, length));
    }

    // Two summaries in eight turns: at 9 and at 15 stored messages.
    expect(store.setSummary).toHaveBeenCalledTimes(2);

    const changed = prompts
      .slice(1)
      .map((prompt, index) => promptPrefixDifference(prompts[index]!, prompt))
      .map((difference) => difference !== undefined);

    expect(changed).toEqual([false, false, false, true, false, false, true]);

    expectStablePromptPrefix(prompts[4]!, prompts[5]!);
    expectStablePromptPrefix(prompts[5]!, prompts[6]!);
  });

  it("sends the same bytes for the same stored summary on a later request", async () => {
    const store = fakeChats();

    await promptOf(store, 9);

    const first = JSON.stringify(await promptOf(store, 11));
    const again = JSON.stringify(await promptOf(store, 11));

    expect(again).toBe(first);
  });

  it("changes the prompt's start on every turn when the history is pruned each time", async () => {
    const pruned = async (length: number): Promise<ModelMessage[]> =>
      convertToModelMessages(history(length).slice(-4));

    expect(
      promptPrefixDifference(await pruned(9), await pruned(11)),
    ).toMatchObject({ index: 0 });
  });
});
