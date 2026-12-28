import type { ModelMessage } from "ai";

import { isSummaryMessage, jsonSchema, tool } from "ai";
import { MockLanguageModelV4 } from "ai/test";
import { describe, expect, it, vi } from "vitest";

import type { Agent } from "../../../src/blocks/agents/index.ts";

import { lastInputTokens } from "../../../src/ai-sdk/agents/compaction.ts";
import {
  compactMessages,
  createAgentRuntime,
  createCompactor,
} from "../../../src/ai-sdk/agents/index.ts";
import {
  expectStablePromptPrefix,
  promptPrefixDifference,
} from "../../../src/testing/index.ts";

const AT = Temporal.Instant.from("2026-01-01T00:00:00Z");

const user = (text: string): ModelMessage => ({ role: "user", content: text });

const assistant = (text: string): ModelMessage => ({
  role: "assistant",
  content: text,
});

const conversation: ModelMessage[] = [
  { role: "system", content: "Be brief" },
  user("one"),
  assistant("1"),
  user("two"),
  assistant("2"),
  user("three"),
];

const usageOf = (input: number) => ({
  inputTokens: { total: input, noCache: input, cacheRead: 0, cacheWrite: 0 },
  outputTokens: { total: 1, text: 1, reasoning: 0 },
});

describe("compactMessages", () => {
  it("replaces the older messages with one summary and keeps the rest", async () => {
    const summarize = vi.fn(async (older: readonly ModelMessage[]) =>
      older.map((message) => String(message.content)).join(" "),
    );

    const compacted = await compactMessages({
      messages: conversation,
      keepRecentExchanges: 1,
      summarize,
    });

    expect(summarize).toHaveBeenCalledOnce();
    expect(compacted[0]).toBe(conversation[0]);
    expect(isSummaryMessage(compacted[1]!)).toBe(true);
    expect(compacted[1]).toMatchObject({ role: "user" });
    expect(compacted.at(-1)).toBe(conversation.at(-1));
    expect(compacted.length).toBeLessThan(conversation.length);
  });

  it("leaves the messages alone when nothing older is there or the summary is empty", async () => {
    const short = [user("hi")];
    const summarize = vi.fn(async () => "never");

    expect(await compactMessages({ messages: short, summarize })).toEqual(
      short,
    );
    expect(summarize).not.toHaveBeenCalled();
    expect(
      await compactMessages({
        messages: conversation,
        keepRecentExchanges: 1,
        summarize: async () => "  ",
      }),
    ).toEqual(conversation);
  });
});

describe("lastInputTokens", () => {
  it("reads the last step's input tokens", () => {
    expect(lastInputTokens([])).toBeUndefined();
    expect(
      lastInputTokens([
        { usage: { ...emptyUsage(), inputTokens: 10 } },
        { usage: { ...emptyUsage(), inputTokens: 900 } },
      ]),
    ).toBe(900);
  });
});

function emptyUsage() {
  return {
    inputTokens: 0,
    inputTokenDetails: {
      noCacheTokens: undefined,
      cacheReadTokens: undefined,
      cacheWriteTokens: undefined,
    },
    outputTokens: 0,
    outputTokenDetails: { textTokens: undefined, reasoningTokens: undefined },
    totalTokens: 0,
  };
}

describe("createAgentRuntime compact.summarize", () => {
  const agent: Agent = {
    id: "a1",
    organizationId: "o1",
    ownerId: "u1",
    slug: "writer",
    name: "Writer",
    description: "",
    instructions: "",
    model: "openai/gpt-5",
    tools: ["look"],
    connectorIds: [],
    knowledgeScopes: [],
    starters: [],
    visibility: "private",
    publishedAt: undefined,
    publishedVersion: undefined,
    version: undefined,
    hasUnpublishedChanges: false,
    installCount: 0,
    ratingCount: 0,
    rating: undefined,
    installed: false,
    myRating: undefined,
    skills: [],
    createdAt: AT,
    updatedAt: AT,
    archivedAt: undefined,
  };

  const look = tool({
    description: "look",
    inputSchema: jsonSchema({ type: "object" }),
    execute: () => Promise.resolve("seen"),
  });

  const twoSteps = () => {
    let step = 0;

    return new MockLanguageModelV4({
      doGenerate: () => {
        step += 1;

        return Promise.resolve(
          step === 1
            ? {
                content: [
                  {
                    type: "tool-call" as const,
                    toolCallId: "c1",
                    toolName: "look",
                    input: "{}",
                  },
                ],
                finishReason: { unified: "tool-calls" as const, raw: "tool" },
                usage: usageOf(5000),
                warnings: [],
              }
            : {
                content: [{ type: "text" as const, text: "Done" }],
                finishReason: { unified: "stop" as const, raw: "stop" },
                usage: usageOf(100),
                warnings: [],
              },
        );
      },
    });
  };

  const run = async (maxInputTokens: number, summarize = vi.fn()) => {
    const mock = twoSteps();

    const runtime = createAgentRuntime({
      authorizeModel: false,
      agent,
      model: () => mock,
      tools: { look },
      policies: { look: "auto" },
      compact: {
        afterInputTokens: maxInputTokens,
        summarize: { maxInputTokens, keepRecentExchanges: 1, summarize },
      },
    });

    await runtime.generate({
      messages: [user("one"), assistant("1"), user("two")],
    });

    return { mock, summarize };
  };

  it("summarizes the older messages once a step's input reaches the limit", async () => {
    const { mock, summarize } = await run(
      1000,
      vi.fn(async () => "They said one."),
    );

    expect(summarize).toHaveBeenCalledOnce();

    const second = mock.doGenerateCalls[1]?.prompt ?? [];

    expect(JSON.stringify(second)).toContain("They said one.");
    expect(JSON.stringify(second)).not.toContain('"text":"one"');
  });

  it("leaves a run below the limit alone", async () => {
    const { summarize } = await run(10_000);

    expect(summarize).not.toHaveBeenCalled();
  });

  it("runs the step on the old messages when the summary fails", async () => {
    const onError = vi.fn();
    const mock = twoSteps();

    const runtime = createAgentRuntime({
      authorizeModel: false,
      agent,
      model: () => mock,
      tools: { look },
      policies: { look: "auto" },
      compact: {
        afterInputTokens: 1000,
        summarize: {
          maxInputTokens: 1000,
          keepRecentExchanges: 1,
          summarize: () => Promise.reject(new Error("model down")),
          onError,
        },
      },
    });

    const result = await runtime.generate({
      messages: [user("one"), assistant("1"), user("two")],
    });

    expect(result.text).toBe("Done");
    expect(onError).toHaveBeenCalledWith(new Error("model down"));
  });

  it("needs no onError and keeps the default exchanges", async () => {
    const mock = twoSteps();
    const summarize = vi.fn(() => Promise.reject(new Error("model down")));

    const runtime = createAgentRuntime({
      authorizeModel: false,
      agent,
      model: () => mock,
      tools: { look },
      policies: { look: "auto" },
      compact: {
        afterInputTokens: 1000,
        summarize: { maxInputTokens: 1000, summarize },
      },
    });

    // Four exchanges stay by default, so the first of five is older.
    const result = await runtime.generate({
      messages: [
        ...["one", "two", "three", "four"].flatMap((text) => [
          user(text),
          assistant(text),
        ]),
        user("five"),
      ],
    });

    expect(result.text).toBe("Done");
    expect(summarize).toHaveBeenCalledOnce();
  });
});

describe("createCompactor", () => {
  const stepWith = (input: number) => ({
    usage: {
      inputTokens: input,
      inputTokenDetails: {
        noCacheTokens: input,
        cacheReadTokens: 0,
        cacheWriteTokens: 0,
      },
      outputTokens: 1,
      outputTokenDetails: { textTokens: 1, reasoningTokens: 0 },
      totalTokens: input + 1,
    },
  });

  const toolCall = (id: string): ModelMessage[] => [
    {
      role: "assistant",
      content: [
        { type: "tool-call", toolCallId: id, toolName: "look", input: {} },
      ],
    },
    {
      role: "tool",
      content: [
        {
          type: "tool-result",
          toolCallId: id,
          toolName: "look",
          output: { type: "text", value: `seen ${id}` },
        },
      ],
    },
  ];

  const start: ModelMessage[] = [user("one"), ...toolCall("c1")];

  it("passes the messages through below the threshold", async () => {
    const compact = createCompactor({
      afterInputTokens: 1000,
      toolCalls: "before-last-message",
    });

    await expect(
      compact({ steps: [stepWith(999)], messages: start }),
    ).resolves.toEqual(start);
    await expect(compact({ steps: [], messages: start })).resolves.toEqual(
      start,
    );
  });

  it("compacts once at the threshold and sends the same head after it", async () => {
    const summarize = vi.fn(async () => "They looked once.");

    const compact = createCompactor({
      afterInputTokens: 1000,
      summarize: { maxInputTokens: 1000, keepRecentExchanges: 1, summarize },
    });

    const grown = [...start, assistant("1"), user("two")];

    const compacted = await compact({
      steps: [stepWith(1200)],
      messages: grown,
    });

    expect(JSON.stringify(compacted)).toContain("They looked once.");
    expect(compacted.length).toBeLessThan(grown.length);

    // The next steps are below the threshold again: the head stays as it is.
    const next = await compact({
      steps: [stepWith(1200), stepWith(300)],
      messages: [...grown, ...toolCall("c2")],
    });

    const later = await compact({
      steps: [stepWith(1200), stepWith(300), stepWith(400)],
      messages: [...grown, ...toolCall("c2"), ...toolCall("c3")],
    });

    expect(summarize).toHaveBeenCalledOnce();

    expectStablePromptPrefix(compacted, next);
    expectStablePromptPrefix(next, later);

    expect(later.slice(-2)).toEqual(toolCall("c3"));
  });

  it("would change the prompt's start on every step without the threshold", async () => {
    const everyStep = createCompactor({
      afterInputTokens: 0,
      toolCalls: "before-last-message",
    });

    const first = await everyStep({
      steps: [stepWith(10)],
      messages: [...start, ...toolCall("c2")],
    });

    const second = await everyStep({
      steps: [stepWith(10), stepWith(10)],
      messages: [...start, ...toolCall("c2"), ...toolCall("c3")],
    });

    expect(promptPrefixDifference(first, second)).toBeDefined();
  });

  it("compacts again when the input reaches the threshold again", async () => {
    const summarize = vi.fn(async () => "Summary.");

    const compact = createCompactor({
      afterInputTokens: 1000,
      summarize: { maxInputTokens: 1000, keepRecentExchanges: 1, summarize },
    });

    const grown = [...start, assistant("1"), user("two")];

    await compact({ steps: [stepWith(1200)], messages: grown });
    await compact({
      steps: [stepWith(1200), stepWith(1500)],
      messages: [...grown, assistant("2"), user("three")],
    });

    expect(summarize).toHaveBeenCalledTimes(2);
  });

  it("uses a head only for the messages it was made from", async () => {
    const compact = createCompactor({
      afterInputTokens: 1000,
      summarize: {
        maxInputTokens: 1000,
        keepRecentExchanges: 1,
        summarize: async () => "Summary.",
      },
    });

    await compact({
      steps: [stepWith(1200)],
      messages: [...start, assistant("1"), user("two")],
    });

    const other = [user("another run"), assistant("a"), user("b")];

    await expect(
      compact({ steps: [stepWith(10)], messages: other }),
    ).resolves.toEqual(other);
  });
});
