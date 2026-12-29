import type { JSONSchema7, ToolSet } from "ai";

import { jsonSchema, tool } from "ai";
import { describe, expect, it, vi } from "vitest";

import { cacheMarker } from "../../../src/ai-sdk/prompt-cache.ts";
import {
  rebuildTools,
  toolManifest,
} from "../../../src/ai-sdk/workflow/index.ts";

const path: JSONSchema7 = {
  type: "object",
  properties: { path: { type: "string" } },
  required: ["path"],
  additionalProperties: false,
};

const tools = {
  write: tool({
    description: "Writes a file.",
    inputSchema: jsonSchema<{ path: string }>(path),
    strict: true,
    replay: "never",
    execute: async () => "written",
  }),
  read: {
    description: ({ context }: { context: { root: string } }) =>
      `Reads a file under ${context.root}.`,
    metadata: { title: "Read", source: "files" },
    replay: "safe",
    inputSchema: jsonSchema<{ path: string }>(path),
    outputSchema: jsonSchema<{ text: string }>({
      type: "object",
      properties: { text: { type: "string" } },
    }),
    providerOptions: cacheMarker("1h"),
    execute: async () => ({ text: "" }),
  },
  archive: tool({
    description: "Archives a file.",
    inputSchema: jsonSchema<{ path: string }>(path),
    execute: async () => "archived",
  }),
  // SAFETY: `read` takes its context from `toolsContext`, and a provider tool
  // has no schema of its own; only its type is read.
  search: { type: "provider", id: "openai.web_search", args: {} },
} as unknown as ToolSet;

const toolsContext = { read: { root: "/srv" } };

describe("toolManifest", () => {
  it("lists the pinned tools first and the rest by name", async () => {
    const manifest = await toolManifest(tools, {
      toolOrder: ["write", "read"],
      toolsContext,
    });

    expect(manifest.map((entry) => entry.name)).toEqual([
      "write",
      "read",
      "archive",
    ]);
  });

  it("gives the same order however the tool set was built", async () => {
    const reversed = Object.fromEntries(Object.entries(tools).toReversed());

    expect(JSON.stringify(await toolManifest(reversed, { toolsContext }))).toBe(
      JSON.stringify(await toolManifest(tools, { toolsContext })),
    );
  });

  it("resolves a description function with the tool's context", async () => {
    const manifest = await toolManifest(tools, { toolsContext });

    expect(manifest.find((entry) => entry.name === "read")).toEqual({
      name: "read",
      description: "Reads a file under /srv.",
      replay: "safe",
      metadata: { title: "Read", source: "files" },
      inputSchema: path,
      outputSchema: {
        type: "object",
        properties: { text: { type: "string" } },
      },
      providerOptions: {
        anthropic: { cacheControl: { type: "ephemeral", ttl: "1h" } },
      },
    });
  });

  it("keeps whether a durable executor may run the tool again", async () => {
    const manifest = await toolManifest(tools, { toolsContext });

    expect(manifest.find((entry) => entry.name === "write")).toMatchObject({
      replay: "never",
      strict: true,
    });
    expect(
      manifest.find((entry) => entry.name === "archive"),
    ).not.toHaveProperty("replay");
  });

  it("carries the approval status of a tool a person has to confirm", async () => {
    const manifest = await toolManifest(tools, {
      toolsContext,
      toolApproval: { write: "user-approval" },
    });

    expect(manifest.find((entry) => entry.name === "write")).toMatchObject({
      approval: "user-approval",
    });
    expect(manifest.find((entry) => entry.name === "read")).not.toHaveProperty(
      "approval",
    );

    const rebuilt = rebuildTools(manifest, { execute: () => undefined });

    expect(rebuilt.toolApproval).toEqual({ write: "user-approval" });
  });

  it("leaves provider tools out", async () => {
    const manifest = await toolManifest(tools, { toolsContext });

    expect(manifest.map((entry) => entry.name)).not.toContain("search");
  });

  it("is plain JSON", async () => {
    const manifest = await toolManifest(tools, { toolsContext });

    expect(structuredClone(manifest)).toEqual(manifest);
    expect(JSON.parse(JSON.stringify(manifest))).toEqual(manifest);
  });
});

describe("rebuildTools", () => {
  it("builds the tools back in the manifest's order", async () => {
    const manifest = await toolManifest(tools, {
      toolOrder: ["write", "read"],
      toolsContext,
    });

    const execute = vi.fn(async () => "ran");

    const rebuilt = rebuildTools(JSON.parse(JSON.stringify(manifest)), {
      execute: () => execute,
    });

    expect(rebuilt.toolOrder).toEqual(["write", "read", "archive"]);
    expect(Object.keys(rebuilt.tools)).toEqual(["write", "read", "archive"]);
    expect(rebuilt.tools["read"]).toMatchObject({
      description: "Reads a file under /srv.",
      metadata: { title: "Read", source: "files" },
      replay: "safe",
      providerOptions: {
        anthropic: { cacheControl: { type: "ephemeral", ttl: "1h" } },
      },
    });
    expect(rebuilt.tools["write"]).toMatchObject({
      replay: "never",
      strict: true,
    });
    expect(rebuilt.tools["read"]?.execute).toBe(execute);
  });

  it("sends the model the same schema as the original tool", async () => {
    const manifest = await toolManifest(tools, { toolsContext });

    const rebuilt = rebuildTools(manifest, { execute: () => undefined });

    const again = await toolManifest(rebuilt.tools, {
      toolOrder: rebuilt.toolOrder,
    });

    expect(again).toEqual(manifest);
    expect(rebuilt.tools["read"]).not.toHaveProperty("execute");
  });

  it("adds what can't be serialized through extend", async () => {
    const manifest = await toolManifest(tools, { toolsContext });
    const toModelOutput = () => ({ type: "text" as const, value: "short" });

    const rebuilt = rebuildTools(manifest, {
      execute: () => undefined,
      extend: (entry) => (entry.name === "read" ? { toModelOutput } : {}),
    });

    expect(rebuilt.tools["read"]?.toModelOutput).toBe(toModelOutput);
    expect(rebuilt.tools["write"]).not.toHaveProperty("toModelOutput");
  });
});
