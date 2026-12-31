import { describe, expect, it } from "vitest";

import type { McpTimingEvent } from "../../src/mcp/index.ts";

import { createSupabase } from "../../src/core/define.ts";
import {
  createMcp,
  defineTool,
  MCP_PROTOCOL_VERSION,
} from "../../src/mcp/index.ts";
import { createTestSigner } from "../../src/testing/jwt.ts";
import { schema } from "../fixtures/generated-camel.ts";

const PROJECT_URL = "https://abcdefghijklmnopqrst.supabase.co";
const USER = "11111111-1111-4111-8111-111111111111";

const env = {
  url: PROJECT_URL,
  publishableKey: "sb_publishable_test",
  jwksUrl: new URL(`${PROJECT_URL}/auth/v1/.well-known/jwks.json`),
};

const signer = await createTestSigner();

describe("createMcp latency timing", () => {
  it("reports latency and responseBytes for initialize, tools/list, and tools/call", async () => {
    const timings: McpTimingEvent[] = [];
    const betterSupabase = createSupabase(schema);

    const mcp = createMcp(betterSupabase, {
      env,
      auth: { jwks: signer.jwks },
      name: "bench-mcp",
      version: "1.0.0",
      onTiming: (event) => {
        timings.push(event);
      },
      tools: [
        defineTool({
          name: "ping_item",
          description: "Returns a compact item payload.",
          permission: null,
          run: () => ({ id: "1", status: "ok" }),
        }),
      ],
    });

    const token = await signer.sign({ sub: USER, role: "authenticated" });

    const post = (body: object): Promise<Response> =>
      mcp.endpoint(
        new Request("https://api.example.com/mcp", {
          method: "POST",
          headers: {
            authorization: `Bearer ${token}`,
            "content-type": "application/json",
            "mcp-protocol-version": "2025-06-18",
          },
          body: JSON.stringify(body),
        }),
      );

    const init = await post({
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: { protocolVersion: MCP_PROTOCOL_VERSION },
    });

    const list = await post({
      jsonrpc: "2.0",
      id: 2,
      method: "tools/list",
      params: {},
    });

    const call = await post({
      jsonrpc: "2.0",
      id: 3,
      method: "tools/call",
      params: { name: "ping_item", arguments: {} },
    });

    expect(init.status).toBe(200);
    expect(list.status).toBe(200);
    expect(call.status).toBe(200);

    expect(timings.map((t) => t.method)).toEqual([
      "initialize",
      "tools/list",
      "tools/call",
    ]);

    expect(timings[2]?.tool).toBe("ping_item");
    expect(timings[2]?.durationMs).toBeGreaterThanOrEqual(0);
    expect(timings[2]?.responseBytes).toBeGreaterThan(0);
  });
});
