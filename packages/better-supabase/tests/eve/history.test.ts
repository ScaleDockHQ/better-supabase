import { describe, expect, it } from "vitest";

import type { AiChat } from "../../src/blocks/ai-chat/ai-chat.ts";

import { dbError } from "../../src/core/errors.ts";
import { AsyncResult } from "../../src/core/result.ts";
import { sessionHistory } from "../../src/eve/history.ts";

const message = (id: string, role: string, text: string) => ({
  id,
  role,
  parts: text === "" ? [{ type: "step-start" }] : [{ type: "text", text }],
});

function chatsWith(path: unknown) {
  return { messages: { path: () => path } } as unknown as Pick<
    AiChat,
    "messages"
  >;
}

describe("sessionHistory", () => {
  it("returns the text messages in eve's history shape", async () => {
    const chats = chatsWith(
      AsyncResult.ok([
        message("1", "user", "hi"),
        message("2", "assistant", ""),
        message("3", "assistant", "hello"),
      ]),
    );

    expect(await sessionHistory(chats, "s")).toEqual([
      { id: "1", role: "user", parts: [{ type: "text", text: "hi" }] },
      { id: "3", role: "assistant", parts: [{ type: "text", text: "hello" }] },
    ]);
  });

  it("keeps the text-only shape when include is text", async () => {
    const chats = chatsWith(
      AsyncResult.ok([
        message("1", "user", "hi"),
        message("3", "assistant", "hello"),
      ]),
    );

    expect(await sessionHistory(chats, "s", { include: "text" })).toEqual([
      { id: "1", role: "user", text: "hi" },
      { id: "3", role: "assistant", text: "hello" },
    ]);
  });

  it("emits a file and a completed tool call as parts", async () => {
    const chats = chatsWith(
      AsyncResult.ok([
        {
          id: "1",
          role: "user",
          parts: [
            { type: "text", text: "see" },
            {
              type: "file",
              mediaType: "image/png",
              url: "https://files.example/a.png",
              filename: "a.png",
            },
          ],
        },
        {
          id: "2",
          role: "assistant",
          parts: [
            {
              type: "tool-call",
              toolCallId: "c1",
              toolName: "lookup",
              input: { q: "a" },
            },
            {
              type: "tool-result",
              toolCallId: "c1",
              toolName: "lookup",
              output: { n: 1 },
            },
            {
              type: "tool-call",
              toolCallId: "c2",
              toolName: "missing",
              input: {},
            },
          ],
        },
      ]),
    );

    expect(await sessionHistory(chats, "s")).toEqual([
      {
        id: "1",
        role: "user",
        parts: [
          { type: "text", text: "see" },
          {
            type: "file",
            mediaType: "image/png",
            filename: "a.png",
            data: new URL("https://files.example/a.png"),
          },
        ],
      },
      {
        id: "2",
        role: "assistant",
        parts: [
          { type: "tool", name: "lookup", input: { q: "a" }, output: { n: 1 } },
        ],
      },
    ]);
  });

  it("keeps the last messages when limited", async () => {
    const chats = chatsWith(
      AsyncResult.ok([
        message("1", "user", "a"),
        message("2", "assistant", "b"),
      ]),
    );

    expect(await sessionHistory(chats, "s", { limit: 1 })).toEqual([
      { id: "2", role: "assistant", parts: [{ type: "text", text: "b" }] },
    ]);
  });

  it("reads an unknown session as empty", async () => {
    const chats = chatsWith(AsyncResult.err(dbError("not_found", "no chat")));

    expect(await sessionHistory(chats, "s")).toEqual([]);
  });

  it("skips a bad file, a system turn and an unfinished tool, and reports a failed tool", async () => {
    const chats = chatsWith(
      AsyncResult.ok([
        { id: "0", role: "system", parts: [{ type: "text", text: "hidden" }] },
        {
          id: "1",
          role: "user",
          parts: [
            { type: "file", mediaType: "image/png", url: "not a url" },
            {
              type: "file",
              mediaType: "image/png",
              url: "https://files.example/b.png",
            },
          ],
        },
        {
          id: "2",
          role: "assistant",
          parts: [
            {
              type: "tool-call",
              toolCallId: "c1",
              toolName: "lookup",
              input: "raw",
            },
            {
              type: "tool-result",
              toolCallId: "c1",
              toolName: "lookup",
              isError: true,
              output: "missing",
            },
            {
              type: "tool-call",
              toolCallId: "c2",
              toolName: "other",
              input: { q: 1 },
            },
            {
              type: "tool-result",
              toolCallId: "c2",
              toolName: "other",
              isError: true,
              output: { n: 1 },
            },
          ],
        },
      ]),
    );

    expect(await sessionHistory(chats, "s", { leafId: "2" })).toEqual([
      {
        id: "1",
        role: "user",
        parts: [
          {
            type: "file",
            mediaType: "image/png",
            data: new URL("https://files.example/b.png"),
          },
        ],
      },
      {
        id: "2",
        role: "assistant",
        parts: [
          { type: "tool", name: "lookup", error: "missing" },
          {
            type: "tool",
            name: "other",
            input: { q: 1 },
            error: "The tool call failed.",
          },
        ],
      },
    ]);
  });

  it("throws when the chat read fails for another reason", async () => {
    const chats = chatsWith(AsyncResult.err(dbError("unexpected", "down")));

    await expect(sessionHistory(chats, "s")).rejects.toThrow("down");
  });
});
