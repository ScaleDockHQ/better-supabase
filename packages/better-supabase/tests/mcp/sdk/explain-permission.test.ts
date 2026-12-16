import type { CallToolResult } from "@modelcontextprotocol/server";

import {
  Client,
  StreamableHTTPClientTransport,
} from "@modelcontextprotocol/client";
import { createMcpHandler, McpServer } from "@modelcontextprotocol/server";
import { describe, expect, it, vi } from "vitest";

import type { ExplainPermissionRequest } from "../../../src/mcp/index.ts";

import { createSupabase } from "../../../src/core/define.ts";
import { dbError } from "../../../src/core/errors.ts";
import { err, ok } from "../../../src/core/result.ts";
import {
  createMcpAuth,
  explainPermissionInput,
  explainPermissionInputSchema,
  registerExplainPermission,
} from "../../../src/mcp/sdk/index.ts";
import { createTestSigner } from "../../../src/testing/jwt.ts";
import { schema } from "../../fixtures/generated-camel.ts";

const PROJECT_URL = "https://abcdefghijklmnopqrst.supabase.co";
const ENDPOINT = "https://tools.test/mcp";
const USER = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";
const signer = await createTestSigner();

const auth = createMcpAuth(createSupabase(schema), {
  env: {
    url: PROJECT_URL,
    publishableKey: "sb_publishable_test",
    jwksUrl: new URL(`${PROJECT_URL}/auth/v1/.well-known/jwks.json`),
  },
  auth: { jwks: signer.jwks },
  resource: ENDPOINT,
});

const explain = vi.fn(
  (userId: string, key: string, _request: ExplainPermissionRequest): unknown =>
    key === "missing.key"
      ? err(dbError("not_found", "no such permission key"))
      : { userId, key, allowed: key === "tasks.read", roles: ["member"] },
);

const app = auth.serve(
  createMcpHandler(() => {
    const server = new McpServer({ name: "permissions", version: "1.0.0" });
    registerExplainPermission(server, { explain });

    return server;
  }),
);

async function connect(): Promise<Client> {
  const client = new Client({ name: "test", version: "1.0.0" });
  const token = await signer.sign({ sub: USER });

  await client.connect(
    new StreamableHTTPClientTransport(new URL(ENDPOINT), {
      requestInit: { headers: { authorization: `Bearer ${token}` } },
      fetch: (url, init) => app(new Request(url, init)),
    }),
  );

  return client;
}

const payload = (result: unknown): unknown =>
  JSON.parse(
    ((result as CallToolResult).content[0] as { readonly text: string }).text,
  );

describe("registerExplainPermission on an MCP SDK server", () => {
  it("lists a read-only tool with the key and userId arguments", async () => {
    const client = await connect();
    const { tools } = await client.listTools();
    const tool = tools.find((each) => each.name === "explain_permission");

    expect(tool).toMatchObject({
      title: "Explain a permission",
      annotations: { readOnlyHint: true, idempotentHint: true },
      inputSchema: {
        type: "object",
        properties: { key: { type: "string" }, userId: { type: "string" } },
        required: ["key"],
      },
    });
  });

  it("explains the verified caller, or the member userId names", async () => {
    const client = await connect();

    const own = await client.callTool({
      name: "explain_permission",
      arguments: { key: "tasks.read" },
    });

    expect(own.isError).toBeFalsy();
    expect(payload(own)).toEqual({
      userId: USER,
      key: "tasks.read",
      allowed: true,
      roles: ["member"],
    });
    expect(own.structuredContent).toEqual(payload(own));

    const other = await client.callTool({
      name: "explain_permission",
      arguments: { key: "tasks.write", userId: OTHER },
    });

    expect(payload(other)).toMatchObject({ userId: OTHER, allowed: false });
    expect(explain).toHaveBeenLastCalledWith(
      OTHER,
      "tasks.write",
      expect.objectContaining({ context: expect.anything() as unknown }),
    );
    expect(explain.mock.lastCall).not.toHaveProperty("2.tenant");
  });

  it("answers a failed Result as a tool error with Problem Details", async () => {
    const client = await connect();

    const result = await client.callTool({
      name: "explain_permission",
      arguments: { key: "missing.key" },
    });

    expect(result.isError).toBe(true);
    expect(payload(result)).toMatchObject({ status: 404 });
  });

  it("refuses arguments outside the schema", async () => {
    const client = await connect();

    const result = await client.callTool({
      name: "explain_permission",
      arguments: { key: "" },
    });

    expect(result.isError).toBe(true);
    expect(
      explainPermissionInputSchema["~standard"].validate({
        key: "tasks.read",
        extra: 1,
      }),
    ).toMatchObject({ issues: [{ path: ["extra"] }] });
    expect(
      explainPermissionInputSchema["~standard"].validate({ key: "a.b" }),
    ).toEqual({ value: { key: "a.b" } });
  });

  it("passes the named tenant and lists the app's own description, schema and meta", async () => {
    const configs: Record<string, unknown>[] = [];
    const callbacks: unknown[] = [];

    const server = {
      registerTool: (
        _name: string,
        config: Record<string, unknown>,
        cb: unknown,
      ) => {
        configs.push(config);
        callbacks.push(cb);

        return {} as never;
      },
    } as unknown as McpServer;

    const ask = vi.fn(
      (userId: string, key: string, request: ExplainPermissionRequest) => ({
        userId,
        key,
        tenant: request.tenant ?? null,
      }),
    );

    registerExplainPermission(server, {
      explain: ask,
      caller: () => USER,
      description: "Why you may or may not.",
      tenant: { argument: "workspaceId", description: "The workspace." },
      self: true,
      outputSchema: explainPermissionInputSchema,
      meta: { scope: "read" },
    });

    expect(configs[0]).toMatchObject({
      description: "Why you may or may not.",
      outputSchema: explainPermissionInputSchema,
      _meta: { scope: "read" },
    });

    const handler = callbacks[0] as (
      args: Record<string, string>,
      ctx: object,
    ) => Promise<CallToolResult>;

    const ctx = { http: {} };

    expect(
      payload(await handler({ key: "a.b", workspaceId: "t2" }, ctx)),
    ).toEqual({ userId: USER, key: "a.b", tenant: "t2" });
    expect(ask).toHaveBeenLastCalledWith(USER, "a.b", {
      tenant: "t2",
      context: ctx,
    });
    expect(payload(await handler({ key: "a.b" }, ctx))).toMatchObject({
      tenant: null,
    });
  });

  it("validates the arguments the options turn on and off", () => {
    const { validate, jsonSchema } = explainPermissionInput({
      tenant: { argument: "workspaceId", required: true },
      self: true,
    })["~standard"];

    expect(jsonSchema.input({ target: "draft-2020-12" })).toMatchObject({
      required: ["key", "workspaceId"],
      additionalProperties: false,
    });
    expect(validate({ key: "a.b", workspaceId: "t2" })).toEqual({
      value: { key: "a.b", workspaceId: "t2" },
    });
    expect(validate({ key: "a.b" })).toMatchObject({
      issues: [{ path: ["workspaceId"] }],
    });
    expect(
      validate({ key: "a.b", workspaceId: 1, userId: OTHER }),
    ).toMatchObject({
      issues: [{ path: ["workspaceId"] }, { path: ["userId"] }],
    });
    expect(
      explainPermissionInput({ tenant: true })["~standard"].validate({
        key: "a.b",
        tenant: "t2",
      }),
    ).toEqual({ value: { key: "a.b", tenant: "t2" } });
  });

  it("uses the caller function when the server verifies tokens itself", async () => {
    const tools = new Map<string, unknown>();

    const server = {
      registerTool: (name: string, _config: unknown, cb: unknown) => {
        tools.set(name, cb);

        return {} as never;
      },
    } as unknown as McpServer;

    registerExplainPermission(server, {
      name: "why",
      explain: (userId, key) => ok({ userId, key }),
      caller: () => OTHER,
    });

    const handler = tools.get("why") as (
      args: { key: string },
      ctx: object,
    ) => Promise<CallToolResult>;

    expect(payload(await handler({ key: "a.b" }, {}))).toEqual({
      userId: OTHER,
      key: "a.b",
    });
  });
});
