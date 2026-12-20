import { describe, expect, it } from "vitest";

import { createSupabase } from "../../src/core/define.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";
import {
  createMcp,
  defineTool,
  MCP_PROTOCOL_VERSION,
  UI_EXTENSION,
  UI_MIME_TYPE,
} from "../../src/mcp/index.ts";
import { bookingPickerView, invoiceView } from "../../src/mcp/views/index.ts";
import { createTestSigner } from "../../src/testing/jwt.ts";
import { schema } from "../fixtures/generated-camel.ts";
import { hostView } from "../mcp/views/fake-host.ts";
import { problems, validatorFor } from "./validator.ts";

const PROJECT_URL = "https://abcdefghijklmnopqrst.supabase.co";
const ENDPOINT = "https://tools.test/mcp";
const signer = await createTestSigner();
const betterSupabase = createSupabase(schema);

const env = {
  url: PROJECT_URL,
  publishableKey: "sb_publishable_test",
  jwksUrl: new URL(`${PROJECT_URL}/auth/v1/.well-known/jwks.json`),
};

const invoice = { kind: "invoice", title: "March", lines: [] };

const mcp = createMcp(betterSupabase, {
  env,
  auth: { jwks: signer.jwks },
  name: "crm",
  version: "1.0.0",
  uiResources: {
    "ui://crm/invoice": invoiceView(),
    "ui://crm/picker": {
      ...bookingPickerView({ holdTool: "hold_slot" }),
      title: "Pick a time",
      csp: { connectDomains: ["wss://live.example.com"] },
      permissions: ["clipboardWrite"],
      domain: "crm.views.example",
    },
  },
  tools: [
    defineTool({
      name: "show_invoice",
      description: "Shows an invoice.",
      permission: null,
      ui: { resourceUri: "ui://crm/invoice" },
      run: () => invoice,
    }),
    defineTool({
      name: "refresh_slots",
      description: "Loads the free times again.",
      permission: null,
      ui: { resourceUri: "ui://crm/picker", visibility: ["app"] },
      run: () => ({ slots: [] }),
    }),
    defineTool({
      name: "long_note",
      description: "Returns too much.",
      permission: null,
      resultBudget: { maxBytes: 200 },
      run: () => ({ note: "x".repeat(2000) }),
    }),
  ],
});

const CAPABLE = {
  extensions: { [UI_EXTENSION]: { mimeTypes: [UI_MIME_TYPE] } },
};

async function post(
  server: Pick<typeof mcp, "fetch">,
  body: unknown,
  headers: Record<string, string> = {},
): Promise<Response> {
  return server.fetch(
    new Request(ENDPOINT, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        authorization: `Bearer ${await signer.sign({ sub: "11111111-1111-4111-8111-111111111111" })}`,
        ...headers,
      },
      body: JSON.stringify(body),
    }),
  );
}

interface Answer {
  readonly result?: Record<string, unknown>;
  readonly error?: { readonly code: number; readonly data?: unknown };
}

/** One 2026-07-28 request. */
async function call(
  method: string,
  params: Record<string, unknown> = {},
  options: {
    readonly name?: string;
    readonly capabilities?: unknown;
    readonly server?: Pick<typeof mcp, "fetch">;
  } = {},
): Promise<Answer> {
  const name = options.name ?? params["uri"] ?? params["name"];

  const response = await post(
    options.server ?? mcp,
    {
      jsonrpc: "2.0",
      id: 1,
      method,
      params: {
        ...params,
        _meta: {
          "io.modelcontextprotocol/protocolVersion": MCP_PROTOCOL_VERSION,
          "io.modelcontextprotocol/clientCapabilities":
            options.capabilities ?? CAPABLE,
        },
      },
    },
    {
      "mcp-protocol-version": MCP_PROTOCOL_VERSION,
      "mcp-method": method,
      ...(typeof name === "string" ? { "mcp-name": name } : {}),
    },
  );

  return (await response.json()) as Answer;
}

/** One request of a client on an older revision. */
async function legacy(
  method: string,
  params: Record<string, unknown> = {},
): Promise<Answer> {
  const response = await post(
    mcp,
    { jsonrpc: "2.0", id: 1, method, params },
    { "mcp-protocol-version": "2025-11-25" },
  );

  return (await response.json()) as Answer;
}

const ofMcp = (name: string) =>
  validatorFor(`mcp-${SPEC_PINS.mcp}.json`, `#/$defs/${name}`);

const ofApps = (name: string) =>
  validatorFor(`mcp-apps-${SPEC_PINS.mcpApps}.json`, `#/$defs/${name}`);

/** The entries under `key` of a result; every entry is an object. */
const entriesOf = (answer: Answer, key: string): Record<string, unknown>[] =>
  (answer.result?.[key] ?? []) as Record<string, unknown>[];

/** `_meta.ui` of a tool or a resource content. */
const uiOf = (entry: Record<string, unknown> | undefined): unknown =>
  ((entry?.["_meta"] ?? {}) as Record<string, unknown>)["ui"];

const toolNames = (answer: Answer): unknown[] =>
  entriesOf(answer, "tools").map((tool) => tool["name"]);

describe(`MCP Apps ${SPEC_PINS.mcpApps}`, () => {
  it("advertises resources and the extension", async () => {
    const { result } = await call("server/discover");

    expect(problems(ofMcp("DiscoverResult"), result)).toEqual([]);
    expect(result?.["capabilities"]).toEqual({
      tools: { listChanged: false },
      resources: { listChanged: false },
      extensions: { "io.modelcontextprotocol/ui": {} },
    });

    const initialized = await legacy("initialize", {
      protocolVersion: "2025-11-25",
      capabilities: CAPABLE,
      clientInfo: { name: "host", version: "1" },
    });

    expect(
      problems(
        validatorFor("mcp-2025-11-25.json", "#/$defs/InitializeResult"),
        initialized.result,
      ),
    ).toEqual([]);
    expect(initialized.result).toMatchObject({
      capabilities: { extensions: { "io.modelcontextprotocol/ui": {} } },
    });
  });

  it("lists the views without their HTML", async () => {
    const { result } = await call("resources/list");

    expect(problems(ofMcp("ListResourcesResult"), result)).toEqual([]);
    expect(result?.["resources"]).toMatchObject([
      {
        uri: "ui://crm/invoice",
        name: "invoice",
        mimeType: "text/html;profile=mcp-app",
      },
      { uri: "ui://crm/picker", title: "Pick a time" },
    ]);
    expect(JSON.stringify(result)).not.toContain("<!doctype");
  });

  it("reads a view with the metadata the host builds its CSP from", async () => {
    const answer = await call("resources/read", { uri: "ui://crm/picker" });

    expect(problems(ofMcp("ReadResourceResult"), answer.result)).toEqual([]);

    const [content] = entriesOf(answer, "contents");

    expect(content?.["mimeType"]).toBe("text/html;profile=mcp-app");
    expect(content?.["text"]).toMatch(/^<!doctype html>/);
    expect(problems(ofApps("McpUiResourceMeta"), uiOf(content))).toEqual([]);
    expect(uiOf(content)).toEqual({
      csp: { connectDomains: ["wss://live.example.com"] },
      permissions: { clipboardWrite: {} },
      domain: "crm.views.example",
      prefersBorder: true,
    });
  });

  it("answers an unknown view with the revision's error", async () => {
    const uri = "ui://crm/nothing";
    const current = await call("resources/read", { uri });

    expect(current.error).toMatchObject({ code: -32_602, data: { uri } });

    const older = await legacy("resources/read", { uri });

    expect(older.error).toMatchObject({ code: -32_002, data: { uri } });
  });

  it("refuses a read whose Mcp-Name is another view", async () => {
    const answer = await call(
      "resources/read",
      { uri: "ui://crm/invoice" },
      { name: "ui://crm/picker" },
    );

    expect(answer.error?.code).toBe(-32_020);
  });

  it("needs a signed-in caller to read a view", async () => {
    const response = await mcp.fetch(
      new Request(ENDPOINT, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({
          jsonrpc: "2.0",
          id: 1,
          method: "resources/read",
          params: { uri: "ui://crm/invoice" },
        }),
      }),
    );

    expect(response.status).toBe(401);
  });

  it("links a tool to its view and still answers with text", async () => {
    const listed = await call("tools/list");

    expect(problems(ofMcp("ListToolsResult"), listed.result)).toEqual([]);

    const [tool] = entriesOf(listed, "tools");

    expect(problems(ofApps("McpUiToolMeta"), uiOf(tool))).toEqual([]);
    expect(uiOf(tool)).toEqual({ resourceUri: "ui://crm/invoice" });

    const called = await call("tools/call", { name: "show_invoice" });

    expect(problems(ofMcp("CallToolResult"), called.result)).toEqual([]);
    expect(called.result?.["structuredContent"]).toEqual(invoice);
    expect(JSON.stringify(called.result?.["content"])).toContain("March");
  });

  it("leaves tools for views out for a client that renders none", async () => {
    expect(toolNames(await call("tools/list"))).toContain("refresh_slots");
    expect(
      toolNames(await call("tools/list", {}, { capabilities: {} })),
    ).toEqual(["show_invoice", "long_note"]);
    expect(
      toolNames(
        await call(
          "tools/list",
          {},
          {
            capabilities: {
              extensions: { [UI_EXTENSION]: { mimeTypes: ["text/other"] } },
            },
          },
        ),
      ),
    ).not.toContain("refresh_slots");
  });

  it("names the values that were cut, for the view", async () => {
    const { result } = await call("tools/call", { name: "long_note" });

    expect(problems(ofMcp("CallToolResult"), result)).toEqual([]);
    expect(result?.["_meta"]).toMatchObject({
      "com.bettersupabase/cut": ["/note"],
      "io.modelcontextprotocol/serverInfo": { name: "crm" },
    });
  });

  it("sends the host only messages the specification defines", async () => {
    const view = hostView(bookingPickerView({ holdTool: "hold_slot" }).html, {
      capabilities: { updateModelContext: { text: {} } },
    });

    await view.ready;

    await view.result({
      content: [],
      structuredContent: {
        serviceId: "cut",
        slots: [
          {
            resourceId: "chair",
            startsAt: "2026-03-02T09:00:00Z",
            localStart: "2026-03-02T10:00:00",
          },
        ],
      },
    });

    await view.root.all("button")[0]?.click();

    const names: Record<string, string> = {
      "ui/initialize": "McpUiInitializeRequest",
      "ui/notifications/initialized": "McpUiInitializedNotification",
      "ui/notifications/size-changed": "McpUiSizeChangedNotification",
      "ui/update-model-context": "McpUiUpdateModelContextRequest",
    };

    expect(view.posted).toHaveLength(4);

    for (const { jsonrpc, id: _id, ...message } of view.posted) {
      expect(jsonrpc).toBe("2.0");
      expect(
        problems(ofApps(names[String(message["method"])] ?? ""), message),
      ).toEqual([]);
    }
  });

  it("offers no resources without views", async () => {
    const plain = createMcp(betterSupabase, {
      env,
      auth: { jwks: signer.jwks },
      name: "plain",
      version: "1.0.0",
    });

    const { result } = await call("server/discover", {}, { server: plain });

    expect(result?.["capabilities"]).toEqual({ tools: { listChanged: false } });

    for (const method of ["resources/list", "resources/read"]) {
      const { error } = await call(method, {}, { server: plain });

      expect(error?.code).toBe(-32_601);
    }
  });

  it.each([
    [{ "ui:///invoice": invoiceView() }, "must start with ui://"],
    [{ "ui://a b": invoiceView() }, "no spaces"],
    [{ "ui://x": { name: "x", html: "<p>x</p>" } }, "HTML5 document"],
    [
      {
        "ui://x": {
          ...invoiceView(),
          csp: { connectDomains: ["https://a.example; script-src *"] },
        },
      },
      "is not an origin",
    ],
    [
      { "ui://x": { ...invoiceView(), csp: { frameDomains: ["*"] } } },
      "is not an origin",
    ],
  ])("refuses the view %#", (uiResources, message) => {
    expect(() =>
      createMcp(betterSupabase, {
        env,
        name: "crm",
        version: "1.0.0",
        uiResources,
      }),
    ).toThrow(message);
  });

  it("refuses a tool that links to a view the server does not have", () => {
    expect(() =>
      createMcp(betterSupabase, {
        env,
        name: "crm",
        version: "1.0.0",
        tools: [
          defineTool({
            name: "show",
            description: "Shows.",
            permission: null,
            ui: { resourceUri: "ui://crm/none" },
            run: () => null,
          }),
        ],
      }),
    ).toThrow('links to "ui://crm/none"');
  });
});
