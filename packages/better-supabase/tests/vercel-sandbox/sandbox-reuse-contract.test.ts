import type { Experimental_SandboxSession } from "ai";

import * as vercelSandboxSdk from "@vercel/sandbox";
import { createServer } from "node:http";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { AiSandbox } from "../../src/blocks/ai-chat/sandboxes.ts";

import { AsyncResult } from "../../src/core/result.ts";
import {
  gatewayOnly,
  vercelSandboxes,
} from "../../src/vercel-sandbox/index.ts";

interface FakeSandboxRecord {
  name: string;
  sessionId: string;
  networkPolicy?: Record<string, unknown>;
  status: "running" | "stopped";
  createdAt: number;
  updatedAt: number;
}

describe("vercelSandboxes reuse contract against real @vercel/sandbox", () => {
  const sandboxes = new Map<string, FakeSandboxRecord>();
  const requests: { method: string; path: string; body?: unknown }[] = [];
  let baseUrl = "";
  let closeServer: () => Promise<void> = () => Promise.resolve();
  let sessionSeq = 0;

  const toWire = (record: FakeSandboxRecord) => ({
    sandbox: {
      name: record.name,
      persistent: true,
      region: "iad1",
      vcpus: 2,
      memory: 4096,
      timeout: 300_000,
      ...(record.networkPolicy === undefined
        ? {}
        : { networkPolicy: record.networkPolicy }),
      createdAt: record.createdAt,
      updatedAt: record.updatedAt,
      currentSessionId: record.sessionId,
      status: record.status,
    },
    session: {
      id: record.sessionId,
      memory: 4096,
      vcpus: 2,
      region: "iad1",
      timeout: 300_000,
      status: record.status,
      requestedAt: record.createdAt,
      createdAt: record.createdAt,
      cwd: "/vercel/sandbox",
      updatedAt: record.updatedAt,
      ...(record.networkPolicy === undefined
        ? {}
        : { networkPolicy: record.networkPolicy }),
    },
    routes: [],
  });

  beforeAll(async () => {
    const server = createServer((req, res) => {
      const chunks: Buffer[] = [];
      req.on("data", (chunk: Buffer) => chunks.push(chunk));
      req.on("end", () => {
        const method = req.method ?? "GET";
        const url = new URL(req.url ?? "/", "http://127.0.0.1");
        const pathname = url.pathname;
        const raw = Buffer.concat(chunks).toString("utf-8");

        const body =
          raw === "" ? undefined : (JSON.parse(raw) as Record<string, unknown>);

        requests.push({
          method,
          path: pathname,
          ...(body === undefined ? {} : { body }),
        });

        const json = (status: number, payload: unknown): void => {
          res.writeHead(status, { "content-type": "application/json" });
          res.end(JSON.stringify(payload));
        };

        // POST /v3/sandboxes (or /v2/sandboxes) -> create
        if (
          method === "POST" &&
          (pathname === "/v3/sandboxes" || pathname === "/v2/sandboxes")
        ) {
          const name = String(body?.["name"] ?? `sb_${String(sessionSeq + 1)}`);
          sessionSeq += 1;
          const now = Date.now();

          const record: FakeSandboxRecord = {
            name,
            sessionId: `ses_${String(sessionSeq)}`,
            networkPolicy: { mode: "deny-all" },
            status: "running",
            createdAt: now,
            updatedAt: now,
          };

          sandboxes.set(name, record);
          json(201, toWire(record));

          return;
        }

        // POST /v2/sandboxes/sessions/:id/network-policy
        const sessionPolicyMatch =
          /^\/v2\/sandboxes\/sessions\/([^/]+)\/network-policy$/u.exec(
            pathname,
          );

        if (method === "POST" && sessionPolicyMatch !== null) {
          const sessionId = decodeURIComponent(sessionPolicyMatch[1]!);

          const record = [...sandboxes.values()].find(
            (r) => r.sessionId === sessionId,
          );

          if (record === undefined) {
            json(404, { error: { code: "not_found", message: "Not found" } });

            return;
          }

          record.networkPolicy = { mode: "custom" };
          record.updatedAt = Date.now();
          json(200, { session: toWire(record).session });

          return;
        }

        // POST /v2/sandboxes/sessions/:id/stop
        const stopMatch = /^\/v2\/sandboxes\/sessions\/([^/]+)\/stop$/u.exec(
          pathname,
        );

        if (method === "POST" && stopMatch !== null) {
          const sessionId = decodeURIComponent(stopMatch[1]!);

          const record = [...sandboxes.values()].find(
            (r) => r.sessionId === sessionId,
          );

          if (record === undefined) {
            json(404, { error: { code: "not_found", message: "Not found" } });

            return;
          }

          record.status = "stopped";
          record.updatedAt = Date.now();
          json(200, {
            session: toWire(record).session,
            sandbox: toWire(record).sandbox,
          });

          return;
        }

        // GET / PATCH /v2/sandboxes/:name
        const byNameMatch = /^\/v2\/sandboxes\/([^/]+)$/u.exec(pathname);

        if (byNameMatch !== null) {
          const name = decodeURIComponent(byNameMatch[1]!);
          const record = sandboxes.get(name);

          if (record === undefined) {
            json(404, {
              error: { code: "sandbox_not_found", message: "Not found" },
            });

            return;
          }

          if (method === "GET") {
            json(200, toWire(record));

            return;
          }

          if (method === "PATCH") {
            if (body?.["networkPolicy"] !== undefined) {
              record.networkPolicy = { mode: "custom" };
            }

            record.updatedAt = Date.now();
            json(200, { sandbox: toWire(record).sandbox, routes: [] });

            return;
          }
        }

        json(404, { error: { code: "not_found", message: "Unknown route" } });
      });
    });

    await new Promise<void>((resolve) => {
      server.listen(0, "127.0.0.1", () => {
        resolve();
      });
    });

    const address = server.address();

    if (address === null || typeof address === "string") {
      throw new Error("Expected TCP address for local sandbox server");
    }

    baseUrl = `http://127.0.0.1:${String(address.port)}`;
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

  it("creates on first forChat without redundant update and refreshes networkPolicy on reuse via real @vercel/sandbox", async () => {
    sandboxes.clear();
    requests.length = 0;

    const row: AiSandbox = {
      id: "row_1",
      organizationId: "org_1",
      chatId: "chat_1",
      userId: "user_1",
      provider: "vercel",
      sandboxId: "chat-chat_1",
      harnessId: undefined,
      containerId: undefined,
      status: "running",
      idleSeconds: 600,
      lastUsedAt: Temporal.Instant.from("2026-12-20T00:00:00Z"),
      expiresAt: undefined,
      stoppedAt: undefined,
      metadata: {},
      error: undefined,
      createdAt: Temporal.Instant.from("2026-12-20T00:00:00Z"),
    };

    const fakeSession: Experimental_SandboxSession = {
      runCommand: () =>
        Promise.resolve({ exitCode: 0, stdout: "", stderr: "" }),
      readFile: () => Promise.resolve(new Uint8Array()),
      writeFile: () => Promise.resolve(),
      listDirectory: () => Promise.resolve([]),
      // SAFETY: structural test stub for @ai-sdk/sandbox-vercel session bridge.
    } as unknown as Experimental_SandboxSession;

    const manager = vercelSandboxes({
      sandboxes: {
        register: () => AsyncResult.ok(row),
        forChat: () => AsyncResult.ok(row),
        touch: () => AsyncResult.ok(true),
      },
      credentials: {
        token: "vercel_test_token",
        teamId: "team_test",
        projectId: "prj_test",
      },
      defaults: { baseUrl, networkPolicy: gatewayOnly("tok_default") },
      load: () => Promise.resolve(vercelSandboxSdk),
      loadSession: () =>
        Promise.resolve({
          createVercelNetworkSandboxSessionFromNativeSandbox: () => fakeSession,
        }),
    });

    // 1. First forChat creates the sandbox via real Sandbox.getOrCreate -> POST /v2/sandboxes
    const first = await manager
      .forChat("org_1", "chat_1", {
        create: { networkPolicy: gatewayOnly("tok_first") },
      })
      .orThrow();

    expect(first.sandbox.name).toBe("chat-chat_1");
    expect(
      requests.filter((r) => r.method === "POST" && r.path === "/v3/sandboxes"),
    ).toHaveLength(1);
    expect(requests.filter((r) => r.method === "PATCH")).toHaveLength(0);

    // 2. Second forChat reuses existing sandbox and calls real sandbox.update({ networkPolicy })
    const second = await manager
      .forChat("org_1", "chat_1", {
        create: { networkPolicy: gatewayOnly("tok_refreshed") },
      })
      .orThrow();

    expect(second.sandbox.name).toBe("chat-chat_1");

    const patchCalls = requests.filter(
      (r) => r.method === "PATCH" && r.path === "/v2/sandboxes/chat-chat_1",
    );

    expect(patchCalls).toHaveLength(1);
    expect(JSON.stringify(patchCalls[0]?.body)).toContain("tok_refreshed");

    // 3. getSandboxSession also reuses existing sandbox and refreshes default networkPolicy
    const session = await manager.getSandboxSession({
      sandboxId: "chat-chat_1",
    });

    expect(session).toBeDefined();

    const patchCallsAfterSession = requests.filter(
      (r) => r.method === "PATCH" && r.path === "/v2/sandboxes/chat-chat_1",
    );

    expect(patchCallsAfterSession).toHaveLength(2);
    expect(JSON.stringify(patchCallsAfterSession[1]?.body)).toContain(
      "tok_default",
    );
  });
});
