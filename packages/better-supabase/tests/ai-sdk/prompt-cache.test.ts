import type { ToolSet } from "ai";

import { jsonSchema } from "ai";
import { describe, expect, it } from "vitest";

import {
  appendContextMessage,
  cacheMarker,
  chatSessionId,
  digestOf,
  markTools,
  promptCacheGatewayOptions,
  resolvePromptCache,
  systemMessages,
} from "../../src/ai-sdk/prompt-cache.ts";

const tools: ToolSet = {
  search: { inputSchema: jsonSchema({ type: "object" }) },
  read: { inputSchema: jsonSchema({ type: "object" }) },
  extra: { inputSchema: jsonSchema({ type: "object" }) },
};

describe("resolvePromptCache", () => {
  it("is off without the option", () => {
    expect(resolvePromptCache(undefined)).toBeUndefined();
    expect(resolvePromptCache(false, { chatId: "c" })).toBeUndefined();
  });

  it("defaults to automatic caching, a chat session and one hour markers", () => {
    expect(resolvePromptCache(true, { chatId: "c1" })).toEqual({
      caching: "auto",
      sessionId: chatSessionId("c1"),
      toolOrder: undefined,
      tools: undefined,
      system: "1h",
    });
  });

  it("marks the tools only with a pinned order", () => {
    expect(resolvePromptCache({ toolOrder: ["search", "read"] })).toMatchObject(
      { toolOrder: ["search", "read"], tools: "1h" },
    );
    expect(resolvePromptCache({ toolOrder: [] })).toMatchObject({
      toolOrder: undefined,
      tools: undefined,
    });
  });

  it("takes explicit markers and a lifetime", () => {
    expect(
      resolvePromptCache({
        toolOrder: ["search"],
        markers: { tools: false, ttl: "5m" },
      }),
    ).toMatchObject({ tools: undefined, system: "5m" });
    expect(
      resolvePromptCache({ toolOrder: ["search"], markers: false }),
    ).toMatchObject({ tools: undefined, system: undefined });
  });

  it("gives the gateway its two options", () => {
    const cache = resolvePromptCache({ sessionId: "s" });

    expect(cache && promptCacheGatewayOptions(cache)).toEqual({
      caching: "auto",
      sessionId: "s",
    });
  });
});

describe("markTools", () => {
  it("marks the last tool of the pinned order that exists", () => {
    const cache = resolvePromptCache({ toolOrder: ["search", "read", "gone"] });

    const marked = markTools(tools, cache);

    expect(marked["read"]?.providerOptions).toEqual(cacheMarker("1h"));
    expect(marked["search"]?.providerOptions).toBeUndefined();
    expect(marked["extra"]?.providerOptions).toBeUndefined();
    // A tool added later comes after the marker and never changes it.
    expect(Object.keys(marked)).toEqual(Object.keys(tools));
  });

  it("leaves the tools alone without a pinned order", () => {
    expect(markTools(tools, resolvePromptCache(true))).toBe(tools);
    expect(markTools(tools, undefined)).toBe(tools);
  });

  it("keeps a tool's own provider options", () => {
    const own = {
      ...tools,
      read: {
        inputSchema: jsonSchema({ type: "object" }),
        providerOptions: { anthropic: { cacheControl: { type: "ephemeral" } } },
      },
    } satisfies ToolSet;

    const marked = markTools(own, resolvePromptCache({ toolOrder: ["read"] }));

    expect(marked.read.providerOptions).toEqual({
      anthropic: { cacheControl: { type: "ephemeral" } },
    });
  });
});

describe("systemMessages", () => {
  it("makes system messages and marks the first", () => {
    const cache = resolvePromptCache(true);

    expect(systemMessages("Rules.", cache)).toEqual([
      { role: "system", content: "Rules.", providerOptions: cacheMarker() },
    ]);
    expect(
      systemMessages(
        [
          { role: "system", content: "Rules." },
          { role: "system", content: "Tenant notes." },
        ],
        cache,
      ),
    ).toEqual([
      { role: "system", content: "Rules.", providerOptions: cacheMarker() },
      { role: "system", content: "Tenant notes." },
    ]);
  });

  it("drops an empty text and marks nothing without a cache", () => {
    expect(systemMessages("")).toEqual([]);
    expect(systemMessages(undefined)).toEqual([]);
    expect(systemMessages({ role: "system", content: "Rules." })).toEqual([
      { role: "system", content: "Rules." },
    ]);
  });

  it("gives the same bytes on every call", () => {
    const cache = resolvePromptCache(true);

    expect(JSON.stringify(systemMessages("Rules.", cache))).toBe(
      JSON.stringify(systemMessages("Rules.", cache)),
    );
  });
});

describe("appendContextMessage", () => {
  const messages = [{ role: "user" as const, content: "Hello" }];

  it("appends the context once and not again while it is the same", async () => {
    const first = await appendContextMessage({
      messages,
      context: "Today is Monday.",
    });

    expect(first.appended).toBe(true);
    expect(first.messages).toEqual([
      ...messages,
      {
        role: "user",
        content: "<turn-context>\nToday is Monday.\n</turn-context>",
      },
    ]);
    expect(first.digest).toBe(await digestOf("Today is Monday."));

    const second = await appendContextMessage({
      messages: first.messages,
      context: " Today is Monday. ",
      lastDigest: first.digest,
    });

    expect(second.appended).toBe(false);
    expect(second.messages).toEqual(first.messages);
    expect(second.digest).toBe(first.digest);
  });

  it("appends a changed context after the earlier messages", async () => {
    const first = await appendContextMessage({ messages, context: "A" });

    const next = await appendContextMessage({
      messages: first.messages,
      context: "B",
      lastDigest: first.digest,
      tag: "page",
    });

    expect(next.appended).toBe(true);
    expect(next.messages.slice(0, first.messages.length)).toEqual(
      first.messages,
    );
    expect(next.messages.at(-1)).toEqual({
      role: "user",
      content: "<page>\nB\n</page>",
    });
  });

  it("adds nothing for an empty context", async () => {
    expect(
      await appendContextMessage({ messages, context: " ", lastDigest: "d" }),
    ).toEqual({ messages, digest: "d", appended: false });
  });
});
