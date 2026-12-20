import {
  Client,
  StreamableHTTPClientTransport,
} from "@modelcontextprotocol/client";
import { afterEach, describe, expect, it, vi } from "vitest";

import type { DecisionEvent } from "../../src/core/decision.ts";
import type {
  ApprovalCall,
  ApprovalElicitation,
} from "../../src/mcp/approval.ts";

import { defineAuthorizer } from "../../src/core/authorizer.ts";
import { createSupabase } from "../../src/core/define.ts";
import { approvalElicitor, pendingApproval } from "../../src/mcp/approval.ts";
import {
  createMcp,
  defineTool,
  MCP_PROTOCOL_VERSION,
} from "../../src/mcp/index.ts";
import { createTestSigner } from "../../src/testing/jwt.ts";
import { schema } from "../fixtures/generated-camel.ts";

const SECRET = "s".repeat(32);
const USER = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";
const ENDPOINT = "https://tools.test/mcp";
const PROJECT_URL = "https://abcdefghijklmnopqrst.supabase.co";
const URL_CLIENT = { elicitation: { url: {} } };

const call = (overrides: Partial<ApprovalCall> = {}): ApprovalCall => ({
  tool: "wire",
  args: { amount: 5, to: "acme" },
  resource: ENDPOINT,
  context: {
    actor: { kind: "user", id: USER },
    tenant: "org_1",
    claims: { sub: USER },
  },
  ...overrides,
});

const create = (overrides: Partial<ApprovalElicitation> = {}) =>
  approvalElicitor({
    url: ({ id }) => `https://crm.test/approvals/${id}`,
    secret: SECRET,
    ...overrides,
  });

const APPROVAL = { id: "apr_1", tool: "wire" };

const mint = async (
  elicitor = create(),
  held: ApprovalCall = call(),
): Promise<string> => {
  const asked = await elicitor.request(held, APPROVAL, URL_CLIENT);

  if (!asked) {
    throw new Error("no input request");
  }

  return asked.requestState;
};

afterEach(() => {
  vi.useRealTimers();
});

describe("approvalElicitor request", () => {
  it("asks for one URL elicitation without leaking the caller", async () => {
    const asked = await create().request(call(), APPROVAL, URL_CLIENT);

    expect(asked).toMatchObject({
      resultType: "input_required",
      inputRequests: {
        approval: {
          method: "elicitation/create",
          params: { mode: "url", url: "https://crm.test/approvals/apr_1" },
        },
      },
    });

    const [, payload = ""] = asked?.requestState.split(".") ?? [];

    expect(atob(payload)).not.toContain(USER);
  });

  it("asks nothing of a client without URL elicitation", async () => {
    for (const capabilities of [
      undefined,
      {},
      { elicitation: {} },
      { elicitation: { form: {} } },
    ]) {
      expect(
        await create().request(call(), APPROVAL, capabilities),
      ).toBeUndefined();
    }
  });

  it("asks nothing for a caller a state can't be bound to", async () => {
    expect(
      await create().request(
        call({ context: undefined }),
        APPROVAL,
        URL_CLIENT,
      ),
    ).toBeUndefined();
  });

  it("refuses a page a client may not open", async () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});

    for (const url of [
      "http://crm.test/approvals",
      "data:text/html,hello",
      "https://user:pass@crm.test/",
      "/approvals",
    ]) {
      expect(
        await create({ url: () => url }).request(call(), APPROVAL, URL_CLIENT),
      ).toBeUndefined();
    }

    expect(
      await create({ url: () => "http://localhost:3000/a" }).request(
        call(),
        APPROVAL,
        URL_CLIENT,
      ),
    ).toBeDefined();

    warn.mockRestore();
  });

  it("throws for a short secret or a lifetime that is no positive number", () => {
    expect(() => create({ secret: "short" })).toThrow("at least 32 bytes");
    expect(() => create({ secret: [] })).toThrow("at least 32 bytes");
    expect(() => create({ secret: [SECRET, "short"] })).toThrow("32 bytes");
    expect(() => create({ ttlSeconds: 0 })).toThrow("positive number");
  });
});

describe("approvalElicitor resume", () => {
  it("resumes the same call, whatever the order of its arguments", async () => {
    const state = await mint();

    expect(
      await create().resume(call({ args: { to: "acme", amount: 5 } }), state, {
        approval: { action: "accept" },
      }),
    ).toEqual({ kind: "resume", approval: "apr_1" });
  });

  it("refuses a state replayed for another call, caller or server", async () => {
    const state = await mint();

    const context = call().context!;

    const others: Partial<ApprovalCall>[] = [
      { args: { amount: 5000, to: "acme" } },
      { args: undefined },
      { tool: "delete_customer" },
      { resource: "https://other.test/mcp" },
      { context: undefined },
      { context: { ...context, actor: { kind: "user", id: OTHER } } },
      { context: { ...context, tenant: "org_2" } },
      {
        context: {
          ...context,
          claims: { sub: USER, act: { kind: "agent", sub: "agent_1" } },
        },
      },
      { context: { ...context, claims: { sub: USER, client_id: "claude" } } },
    ];

    for (const other of others) {
      expect(await create().resume(call(other), state, undefined)).toEqual({
        kind: "refused",
      });
    }
  });

  it("refuses an altered or forged state", async () => {
    const state = await mint();
    const [version, payload = "", mac = ""] = state.split(".");

    const altered = btoa(
      atob(payload.replaceAll("-", "+").replaceAll("_", "/")).replace(
        "apr_1",
        "apr_2",
      ),
    ).replaceAll("=", "");

    const forged: unknown[] = [
      `${version}.${altered}.${mac}`,
      `${version}.${payload}.${mac.slice(0, -1)}${mac.endsWith("0") ? "1" : "0"}`,
      `${version}.${payload}.`,
      `${version}.${payload}`,
      `v2.${payload}.${mac}`,
      `${state}.x`,
      `${state}${"x".repeat(4096)}`,
      "",
      7,
      null,
      { approval: "apr_1" },
      await mint(create({ secret: "z".repeat(32) })),
    ];

    for (const value of forged) {
      expect(await create().resume(call(), value, undefined)).toEqual({
        kind: "refused",
      });
    }
  });

  it("runs an expired state as a first call", async () => {
    vi.useFakeTimers({ toFake: ["Date"] });
    const state = await mint(create({ ttlSeconds: 60 }));
    vi.advanceTimersByTime(61_000);

    expect(await create().resume(call(), state, undefined)).toEqual({
      kind: "none",
    });
    expect(await create().resume(call(), undefined, undefined)).toEqual({
      kind: "none",
    });
  });

  it("accepts an earlier secret while it rotates", async () => {
    const old = await mint(create({ secret: "o".repeat(32) }));

    expect(
      await create({ secret: [SECRET, "o".repeat(32)] }).resume(
        call(),
        old,
        undefined,
      ),
    ).toMatchObject({ kind: "resume" });
  });

  it("resumes one call per state when `seen` records it", async () => {
    const ids = new Set<string>();

    const elicitor = create({
      seen: (id) => {
        const known = ids.has(id);
        ids.add(id);

        return known;
      },
    });

    const state = await mint(elicitor);

    expect(await elicitor.resume(call(), state, undefined)).toMatchObject({
      kind: "resume",
    });
    expect(await elicitor.resume(call(), state, undefined)).toEqual({
      kind: "refused",
    });

    const broken = create({
      seen: () => {
        throw new Error("redis is down");
      },
    });

    expect(await broken.resume(call(), state, undefined)).toEqual({
      kind: "refused",
    });
  });

  it("stops on decline and cancel", async () => {
    const state = await mint();

    for (const action of ["decline", "cancel"]) {
      expect(
        await create().resume(call(), state, { approval: { action } }),
      ).toEqual({ kind: "declined" });
    }
  });
});

describe("pendingApproval", () => {
  it("reads the approval of an APPROVAL_REQUIRED error only", () => {
    const problem = {
      code: "APPROVAL_REQUIRED",
      permission: "payments.wire",
      approval: { id: "apr_1" },
    };

    const result = (structuredContent: object, isError = true) => ({
      content: [],
      structuredContent: { ...structuredContent },
      isError,
    });

    expect(pendingApproval("wire", result(problem))).toEqual({
      id: "apr_1",
      tool: "wire",
      permission: "payments.wire",
    });
    expect(pendingApproval("wire", result(problem, false))).toBeUndefined();
    expect(
      pendingApproval("wire", result({ code: "APPROVAL_REQUIRED" })),
    ).toBeUndefined();
  });
});

describe("createMcp approval elicitation", async () => {
  const signer = await createTestSigner();
  const decisions: DecisionEvent[] = [];
  const sent: unknown[] = [];

  const mcp = createMcp(createSupabase(schema), {
    env: {
      url: PROJECT_URL,
      publishableKey: "sb_publishable_test",
      jwksUrl: new URL(`${PROJECT_URL}/auth/v1/.well-known/jwks.json`),
    },
    auth: { jwks: signer.jwks },
    name: "crm",
    version: "1.0.0",
    resource: ENDPOINT,
    onDecision: (event) => {
      decisions.push(event);
    },
    approval: {
      elicitation: {
        url: ({ id }) => `https://crm.test/approvals/${id}`,
        secret: SECRET,
      },
    },
    authorizer: defineAuthorizer({
      name: "approvals",
      key: (ref: string) => ref,
      evaluate: (request) =>
        request.context.approval === "apr_1"
          ? { outcome: "granted" }
          : { outcome: "approval-required", approval: { id: "apr_1" } },
    }),
    tools: [
      defineTool({
        name: "wire",
        description: "Wire money",
        permission: "payments.wire",
        inputSchema: { type: "object" },
        run: (args: unknown) => {
          sent.push(args);

          return { sent: true };
        },
      }),
      defineTool({
        name: "open",
        description: "Open to everyone",
        permission: null,
        run: () => "open",
      }),
    ],
  });

  const post = async (
    params: Record<string, unknown>,
    claims: Record<string, unknown> = {},
    capabilities: object = URL_CLIENT,
  ) => {
    const token = await signer.sign({ sub: USER, ...claims });

    const response = await mcp.fetch(
      new Request(ENDPOINT, {
        method: "POST",
        headers: {
          authorization: `Bearer ${token}`,
          "content-type": "application/json",
          "mcp-protocol-version": MCP_PROTOCOL_VERSION,
          "mcp-method": "tools/call",
          "mcp-name": "wire",
        },
        body: JSON.stringify({
          jsonrpc: "2.0",
          id: 1,
          method: "tools/call",
          params: {
            name: "wire",
            arguments: { amount: 5 },
            ...params,
            _meta: {
              "io.modelcontextprotocol/protocolVersion": MCP_PROTOCOL_VERSION,
              "io.modelcontextprotocol/clientCapabilities": capabilities,
            },
          },
        }),
      }),
    );

    return (await response.json()) as {
      error?: { code: number; data?: unknown };
      result?: Record<string, unknown> & { requestState?: string };
    };
  };

  it("runs the call once after the SDK client's user accepted", async () => {
    sent.length = 0;
    const opened: string[] = [];

    const client = new Client(
      { name: "test", version: "1.0.0" },
      { versionNegotiation: { mode: "auto" }, capabilities: URL_CLIENT },
    );

    client.setRequestHandler("elicitation/create", (request) => {
      opened.push("url" in request.params ? request.params.url : "");

      return { action: "accept" };
    });

    const token = await signer.sign({ sub: USER });

    await client.connect(
      new StreamableHTTPClientTransport(new URL(ENDPOINT), {
        requestInit: { headers: { authorization: `Bearer ${token}` } },
        fetch: (url, init) => mcp.fetch(new Request(url, init)),
      }),
    );

    const result = await client.callTool({
      name: "wire",
      arguments: { amount: 5 },
    });

    expect(result.structuredContent).toEqual({ sent: true });
    expect(opened).toEqual(["https://crm.test/approvals/apr_1"]);
    expect(sent).toEqual([{ amount: 5 }]);

    await client.close();
  });

  it("refuses a state with other arguments, another user or a changed byte", async () => {
    const { result } = await post({});

    expect(result?.["resultType"]).toBe("input_required");
    expect(result).not.toHaveProperty("isError");

    const requestState = result?.requestState;
    sent.length = 0;
    decisions.length = 0;

    const attempts = [
      await post({ requestState, arguments: { amount: 5000 } }),
      await post({ requestState }, { sub: OTHER }),
      await post({ requestState: `${requestState}0` }),
    ];

    for (const { error } of attempts) {
      expect(error).toMatchObject({
        code: -32_602,
        data: { reason: "invalid_request_state" },
      });
    }

    expect(sent).toEqual([]);
    expect(decisions.map((event) => event.outcome)).toEqual([
      "denied",
      "denied",
      "denied",
    ]);
  });

  it("reports a declined approval as a tool error", async () => {
    const { result } = await post({});

    const declined = await post({
      requestState: result?.requestState,
      inputResponses: { approval: { action: "decline" } },
    });

    expect(declined.result).toMatchObject({
      resultType: "complete",
      isError: true,
      structuredContent: { code: "APPROVAL_DECLINED" },
    });
  });

  it("keeps the problem for a client without URL elicitation", async () => {
    expect((await post({}, {}, {})).result).toMatchObject({
      resultType: "complete",
      isError: true,
      structuredContent: {
        code: "APPROVAL_REQUIRED",
        approval: { id: "apr_1" },
      },
    });
  });

  it("limits an agent to the tools its token delegates", async () => {
    const act = { kind: "agent", sub: "agent_1", tools: ["open"] };

    expect((await post({}, { act })).result).toMatchObject({
      isError: true,
      structuredContent: { code: "AGENT_TOOL_NOT_DELEGATED" },
    });

    const token = await signer.sign({ sub: USER, act });

    const listed = await mcp.fetch(
      new Request(ENDPOINT, {
        method: "POST",
        headers: { authorization: `Bearer ${token}` },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }),
      }),
    );

    expect(await listed.json()).toMatchObject({
      result: { tools: [{ name: "open" }] },
    });
  });
});
