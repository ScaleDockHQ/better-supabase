import type { ToolSet } from "ai";

import { jsonSchema } from "ai";
import { describe, expect, it } from "vitest";

import { agentTurnOptions } from "../../src/ai-sdk/index.ts";

const makeTool = (description: string): ToolSet[string] => ({
  description,
  inputSchema: jsonSchema({ type: "object" }),
});

describe("agentTurnOptions", () => {
  it("builds deterministic turn settings without an agents block row", () => {
    const tools: ToolSet = {
      z_optional: makeTool("optional z"),
      core_b: makeTool("core b"),
      a_optional: makeTool("optional a"),
      core_a: makeTool("core a"),
    };

    const settings = agentTurnOptions({
      tools,
      coreToolNames: ["core_a", "core_b"],
      instructions: [
        { role: "system", content: "Static system prompt." },
        { role: "system", content: "Dynamic per-tenant context." },
      ],
      gateway: {
        context: { userId: "u1", organizationId: "o1", feature: "assistant" },
        inferenceRegion: "eu",
        speed: "fast",
        sessionId: "chat:42",
      },
      reasoningEffort: "medium",
    });

    expect(settings.allowSystemInMessages).toBe(false);
    expect(settings.reasoning).toBe("medium");
    expect(settings.toolOrder).toEqual([
      "core_a",
      "core_b",
      "a_optional",
      "z_optional",
    ]);

    // Cache marker goes on the last present core tool, not dynamic tools.
    expect(settings.tools?.["core_a"]?.providerOptions).toBeUndefined();
    expect(settings.tools?.["core_b"]?.providerOptions).toEqual({
      anthropic: { cacheControl: { type: "ephemeral", ttl: "1h" } },
    });
    expect(settings.tools?.["a_optional"]?.providerOptions).toBeUndefined();
    expect(settings.tools?.["z_optional"]?.providerOptions).toBeUndefined();

    // First system message carries the cache marker; second stays unmarked.
    expect(settings.instructions).toEqual([
      {
        role: "system",
        content: "Static system prompt.",
        providerOptions: {
          anthropic: { cacheControl: { type: "ephemeral", ttl: "1h" } },
        },
      },
      { role: "system", content: "Dynamic per-tenant context." },
    ]);

    expect(settings.providerOptions.gateway).toEqual({
      user: "u1",
      tags: ["org:o1", "feature:assistant"],
      inferenceRegion: { scope: "zone", geoRegion: "eu" },
      speed: "fast",
      sessionId: "chat:42",
    });
  });

  it("respects explicit toolNames order and disables markers when promptCache is false", () => {
    const tools: ToolSet = {
      search: makeTool("search"),
      extra_two: makeTool("two"),
      extra_one: makeTool("one"),
    };

    const settings = agentTurnOptions({
      tools,
      coreToolNames: ["search"],
      toolNames: ["extra_two", "extra_one"],
      instructions: "Be concise.",
      promptCache: false,
      providerOptions: { openai: { store: false } },
    });

    expect(settings.toolOrder).toEqual(["search", "extra_two", "extra_one"]);
    expect(settings.tools?.["search"]?.providerOptions).toBeUndefined();
    expect(settings.instructions).toEqual([
      { role: "system", content: "Be concise." },
    ]);
    expect(settings.providerOptions).toEqual({
      openai: { store: false },
      gateway: {},
    });
  });

  it("forwards allowFallbackFromFast and handles omitted tools and instructions", () => {
    const options = agentTurnOptions({
      gateway: { speed: "fast", allowFallbackFromFast: true },
    });

    expect(options.tools).toBeUndefined();
    expect(options.toolOrder).toBeUndefined();
    expect(options.instructions).toEqual([]);
    expect(options.providerOptions.gateway).toEqual({
      speed: "fast",
      allowFallbackFromFast: true,
    });
  });
});
