import { createServer } from "node:http";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type {
  ConnectorServer,
  Connectors,
} from "../../../src/blocks/connectors/connectors.ts";
import type {
  CredentialProvider,
  CredentialSubject,
} from "../../../src/credentials/provider.ts";

import { connectTools } from "../../../src/ai-sdk/mcp/index.ts";
import { AsyncResult } from "../../../src/core/result.ts";

describe("connectTools MCP subject contract over local HTTP transport", () => {
  let serverUrl = "";
  let closeServer: () => Promise<void> = () => Promise.resolve();
  const receivedAuthHeaders: string[] = [];

  beforeAll(async () => {
    const server = createServer((req, res) => {
      const chunks: Buffer[] = [];
      req.on("data", (chunk: Buffer) => chunks.push(chunk));
      req.on("end", () => {
        const auth = req.headers.authorization;

        if (typeof auth === "string") {
          receivedAuthHeaders.push(auth);
        }

        if (req.method !== "POST") {
          res.writeHead(405);
          res.end();

          return;
        }

        const rpc = JSON.parse(Buffer.concat(chunks).toString("utf-8")) as {
          id?: string | number;
          method?: string;
          params?: { name?: string; arguments?: Record<string, unknown> };
        };

        const reply = (result: unknown): void => {
          res.writeHead(200, { "content-type": "application/json" });
          res.end(
            JSON.stringify({ jsonrpc: "2.0", id: rpc.id ?? null, result }),
          );
        };

        if (rpc.method === "initialize") {
          reply({
            protocolVersion: "2025-06-18",
            capabilities: { tools: {} },
            serverInfo: { name: "local-test-mcp", version: "1.0.0" },
          });

          return;
        }

        if (rpc.method === "notifications/initialized") {
          res.writeHead(202);
          res.end();

          return;
        }

        if (rpc.method === "tools/list") {
          reply({
            tools: [
              {
                name: "search_docs",
                description: "Read-only search",
                inputSchema: {
                  type: "object",
                  properties: { q: { type: "string" } },
                },
                annotations: { readOnlyHint: true },
              },
              {
                name: "delete_doc",
                description: "Mutating action",
                inputSchema: {
                  type: "object",
                  properties: { id: { type: "string" } },
                },
              },
            ],
          });

          return;
        }

        if (rpc.method === "tools/call") {
          reply({
            content: [
              {
                type: "text",
                text: `ran:${String(rpc.params?.name)}:${String(rpc.params?.arguments?.["q"] ?? "")}`,
              },
            ],
          });

          return;
        }

        res.writeHead(400);
        res.end();
      });
    });

    await new Promise<void>((resolve) => {
      server.listen(0, "127.0.0.1", () => {
        resolve();
      });
    });

    const address = server.address();

    if (address === null || typeof address === "string") {
      throw new Error("Expected TCP address for local MCP server");
    }

    serverUrl = `http://127.0.0.1:${String(address.port)}/mcp`;
    closeServer = () =>
      new Promise<void>((resolve, reject) => {
        server.close((error) => {
          if (error) {
            reject(error);
          } else {
            resolve();
          }
        });
      });
  });

  afterAll(async () => {
    await closeServer();
  });

  function fakeConnectors(): Connectors {
    return {
      fingerprints: { check: () => AsyncResult.ok("approved" as const) },
      sessions: {
        get: () => AsyncResult.ok(null),
        upsert: () => AsyncResult.ok(null),
        forget: () => AsyncResult.ok(false),
      },
      // SAFETY: connectTools only calls fingerprints.check and sessions.* in this flow.
    } as unknown as Connectors;
  }

  function makeServer(
    overrides: Partial<ConnectorServer> = {},
  ): ConnectorServer {
    return {
      id: "srv_1",
      organizationId: "org_1",
      name: "docs",
      url: serverUrl,
      transport: "http",
      authType: "oauth",
      credentialRef: undefined,
      scopes: ["read"],
      clientMetadata: {},
      enabled: true,
      grant: {
        id: "g_1",
        userId: "user_1",
        serverId: "srv_1",
        organizationId: "org_1",
        credentialRef: { provider: "docs", tenant: "org_1" },
        scopes: ["read"],
        expiresAt: undefined,
        grantedAt: Temporal.Instant.from("2026-01-01T00:00:00Z"),
        revokedAt: undefined,
      },
      createdAt: Temporal.Instant.from("2026-01-01T00:00:00Z"),
      updatedAt: Temporal.Instant.from("2026-01-01T00:00:00Z"),
      fields: {},
      ...overrides,
    };
  }

  it("propagates supabaseUrl and subjectIssuer precedence into CredentialProvider and talks to a real local MCP server", async () => {
    const seenSubjects: CredentialSubject[] = [];

    const credentials: CredentialProvider = {
      apiVersion: 1,
      name: "recording",
      capabilities: () => ({
        userSubjects: true,
        authorization: false,
        revoke: true,
        inbound: false,
      }),
      getToken: (_ref, opts) => {
        seenSubjects.push(opts.subject);

        const issuerTag =
          opts.subject.type === "user"
            ? (opts.subject.issuer ?? "none")
            : "app";

        return AsyncResult.ok({
          token: `tok_${issuerTag}`,
          headers: { Authorization: `Bearer tok_${issuerTag}` },
        });
      },
      revoke: () => AsyncResult.ok(true),
    };

    receivedAuthHeaders.length = 0;

    // 1. supabaseUrl derives `<supabaseUrl>/auth/v1` issuer
    const fromSupabaseUrl = await connectTools({
      connectors: fakeConnectors(),
      server: makeServer(),
      userId: "user_1",
      supabaseUrl: "https://abc.supabase.co",
      credentials,
      protocolVersionDiscovery: false,
    }).orThrow();

    try {
      expect(seenSubjects.at(-1)).toEqual({
        type: "user",
        id: "user_1",
        issuer: "https://abc.supabase.co/auth/v1",
      });
      expect(Object.keys(fromSupabaseUrl.tools)).toEqual([
        "search_docs",
        "delete_doc",
      ]);
      expect(fromSupabaseUrl.toolApproval).toEqual({
        delete_doc: "user-approval",
      });
      expect(receivedAuthHeaders.at(-1)).toBe(
        "Bearer tok_https://abc.supabase.co/auth/v1",
      );
    } finally {
      await fromSupabaseUrl.close();
    }

    // 2. subjectIssuer overrides supabaseUrl when both are provided
    const fromExplicitIssuer = await connectTools({
      connectors: fakeConnectors(),
      server: makeServer(),
      userId: "user_1",
      supabaseUrl: "https://abc.supabase.co",
      subjectIssuer: "https://custom.issuer.example",
      credentials,
      protocolVersionDiscovery: false,
    }).orThrow();

    try {
      expect(seenSubjects.at(-1)).toEqual({
        type: "user",
        id: "user_1",
        issuer: "https://custom.issuer.example",
      });
      expect(receivedAuthHeaders.at(-1)).toBe(
        "Bearer tok_https://custom.issuer.example",
      );
    } finally {
      await fromExplicitIssuer.close();
    }

    // 3. No issuer passed -> plain user subject without issuer
    const withoutIssuer = await connectTools({
      connectors: fakeConnectors(),
      server: makeServer(),
      userId: "user_1",
      credentials,
      protocolVersionDiscovery: false,
    }).orThrow();

    try {
      expect(seenSubjects.at(-1)).toEqual({ type: "user", id: "user_1" });
    } finally {
      await withoutIssuer.close();
    }
  });
});
