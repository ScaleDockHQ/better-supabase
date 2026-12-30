import type { Tool } from "ai";

import { tool, jsonSchema } from "ai";
import { MockLanguageModelV4 } from "ai/test";
import { describe, expect, it, vi } from "vitest";

import type { ExtractMemoriesPayload } from "../../../src/ai-sdk/memory/index.ts";
import type {
  Memory,
  MemoryCommand,
  MemoryRecord,
} from "../../../src/blocks/memory/index.ts";
import type { Job } from "../../../src/blocks/queue/types.ts";

import {
  anthropicMemory,
  extractMemories,
  memoryTool,
  recallTool,
  withMemory,
} from "../../../src/ai-sdk/memory/index.ts";
import { systemMessages } from "../../../src/ai-sdk/prompt-cache.ts";
import { dbError, DbException } from "../../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../../src/core/result.ts";
import { SPEC_PINS } from "../../../src/core/spec-pins.ts";

const okResult = <T>(value: T) => AsyncResult.from(async () => ok(value));

const failed = (message: string) =>
  AsyncResult.from(async () => err(dbError("forbidden", message)));

const options = { toolCallId: "c1", messages: [], context: {} };

function fakeMemory(over: Partial<Record<string, unknown>> = {}) {
  const run = vi.fn(({ command }: { command: MemoryCommand }) =>
    command.command === "delete" ? failed("no such file") : okResult("done"),
  );

  const search = vi.fn(() =>
    okResult([{ id: "m1", content: "Likes tea", score: 1, similarity: 0.9 }]),
  );

  const saveExtracted = vi.fn(
    ({
      facts,
    }: {
      facts: readonly string[];
    }): ReturnType<Memory["saveExtracted"]> =>
      okResult(
        facts.map((fact) => ({ content: fact }) as unknown as MemoryRecord),
      ),
  );

  const memory = {
    run,
    archival: { search },
    render: () => okResult("<memories></memories>"),
    saveExtracted,
    ...over,
  };

  // SAFETY: the adapters call only these members.
  return { memory: memory as unknown as Memory, run, search, saveExtracted };
}

describe("memoryTool", () => {
  it("runs commands and returns failures as text", async () => {
    const { memory, run } = fakeMemory();
    const ns = { scope: "agent" as const, agentId: "a1" };
    const memoryCommands = memoryTool(memory, "org", ns);

    expect(memoryCommands.description).toContain("/memories");
    expect(
      await memoryCommands.execute?.(
        { command: "view", path: "/memories" },
        options,
      ),
    ).toBe("done");
    expect(run).toHaveBeenCalledWith({
      organizationId: "org",
      command: { command: "view", path: "/memories" },
      ns,
    });
    expect(
      await memoryCommands.execute?.(
        { command: "delete", path: "/memories/x" },
        options,
      ),
    ).toBe("Error: no such file");
  });
});

describe("anthropicMemory", () => {
  it("backs the provider's pinned memory tool with the block", async () => {
    const { memory } = fakeMemory();
    let execute: ((input: MemoryCommand) => Promise<string>) | undefined;

    const provided: Tool = tool({
      inputSchema: jsonSchema<MemoryCommand>({}),
      execute: (input) => execute?.(input) ?? Promise.resolve(""),
    });

    const tools = {
      memory_20250818: vi.fn((opts: { execute: typeof execute & {} }) => {
        execute = opts.execute;

        return provided;
      }),
    };

    expect(anthropicMemory(tools, memory, "org")).toBe(provided);
    expect(tools.memory_20250818).toHaveBeenCalledOnce();
    expect(SPEC_PINS.anthropicMemoryTool).toBe("20250818");
    expect(await execute?.({ command: "view", path: "/memories" })).toBe(
      "done",
    );
  });
});

describe("recallTool", () => {
  it("searches archival memory", async () => {
    const { memory, search } = fakeMemory();
    const recall = recallTool(memory, "org", undefined, { k: 2 });

    expect(recall.description).toContain("remember");

    const signal = new AbortController().signal;

    expect(
      await recall.execute?.(
        { query: "drinks" },
        { ...options, abortSignal: signal },
      ),
    ).toEqual({ memories: [{ id: "m1", content: "Likes tea" }] });
    expect(search).toHaveBeenCalledWith({
      organizationId: "org",
      query: "drinks",
      k: 2,
      signal,
    });

    await recallTool(memory, "org", undefined, { description: "d" }).execute?.(
      { query: "q" },
      options,
    );

    expect(search).toHaveBeenLastCalledWith({
      organizationId: "org",
      query: "q",
      k: 5,
    });

    const { memory: failing } = fakeMemory({
      archival: { search: () => failed("denied") },
    });

    await expect(
      recallTool(failing, "org").execute?.({ query: "q" }, options),
    ).rejects.toThrow("denied");
    await expect(
      recallTool(failing, "org").execute?.({ query: "q" }, options),
    ).rejects.toBeInstanceOf(DbException);
  });

  it("drops the memories the results filter removes", async () => {
    const { memory } = fakeMemory();
    const results = vi.fn(() => []);

    expect(
      await recallTool(memory, "org", undefined, { results }).execute?.(
        { query: "drinks" },
        options,
      ),
    ).toEqual({ memories: [] });
    expect(results).toHaveBeenCalledWith(
      [expect.objectContaining({ id: "m1" })],
      { query: "drinks" },
    );
  });
});

describe("withMemory", () => {
  it("returns core memory as one system message", async () => {
    const { memory } = fakeMemory();
    const messages = await withMemory(memory, "org");

    expect(messages).toHaveLength(1);
    expect(messages[0]).toMatchObject({ role: "system" });
    expect(messages[0]?.content).toMatch(/^What you remember/);
  });

  it("returns no message when nothing is remembered or memory can't be read", async () => {
    const empty = fakeMemory({ render: () => okResult("") }).memory;

    expect(await withMemory(empty, "org")).toEqual([]);

    const broken = fakeMemory({ render: () => failed("x") }).memory;

    expect(await withMemory(broken, "org")).toEqual([]);
  });

  it("leaves the static instructions as the first system message", async () => {
    const { memory } = fakeMemory();

    const instructions = [
      ...systemMessages("Be brief."),
      ...(await withMemory(memory, "org")),
    ];

    expect(instructions[0]).toEqual({ role: "system", content: "Be brief." });
    expect(instructions).toHaveLength(2);
  });
});

function factModel(facts: readonly string[]) {
  return new MockLanguageModelV4({
    doGenerate: async () => ({
      content: [{ type: "text", text: JSON.stringify({ elements: facts }) }],
      finishReason: { unified: "stop", raw: "stop" },
      usage: {
        inputTokens: { total: 5, noCache: 5, cacheRead: 0, cacheWrite: 0 },
        outputTokens: { total: 5, text: 5, reasoning: 0 },
      },
      warnings: [],
    }),
  });
}

describe("extractMemories", () => {
  // SAFETY: the handler never reads the job.
  const job = {} as Job<ExtractMemoriesPayload>;

  it("saves the facts the model finds for the owner", async () => {
    const { memory, saveExtracted } = fakeMemory();

    const handler = extractMemories({
      model: factModel(["Likes tea", "Works at Acme", "Third"]),
      memory,
      maxFacts: 2,
    });

    const saved = await handler(
      {
        organization_id: "org",
        owner_id: "u1",
        text: "I like tea and work at Acme",
        source_message_id: "m9",
        scope: "agent",
        agent_id: "a1",
      },
      job,
      new AbortController().signal,
    );

    expect(saved).toBe(2);
    expect(saveExtracted).toHaveBeenCalledWith({
      organizationId: "org",
      facts: ["Likes tea", "Works at Acme"],
      ns: { ownerId: "u1", scope: "agent", agentId: "a1" },
      sourceMessageId: "m9",
    });
  });

  it("throws when saving fails", async () => {
    const { memory } = fakeMemory({ saveExtracted: () => failed("db down") });

    const handler = extractMemories({
      model: factModel([]),
      memory,
      instructions: "Find facts.",
    });

    await expect(
      handler(
        { organization_id: "org", owner_id: "u1", text: "hi" },
        job,
        new AbortController().signal,
      ),
    ).rejects.toSatisfy(
      (error) => error instanceof DbException && error.message === "db down",
    );
  });
});
