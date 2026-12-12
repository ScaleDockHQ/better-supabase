import { describe, expect, it } from "vitest";

import type { IdempotencyClaims } from "../../../src/core/idempotent-write.ts";

import { createSync } from "../../../src/blocks/sync/index.ts";
import { AsyncResult } from "../../../src/core/result.ts";

const AT = "2026-10-22T10:00:00.123456Z";

function transport(results: Record<string, unknown>) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    call(_schema: string, fn: string, args: Record<string, unknown>) {
      calls.push([fn, args]);

      return Promise.resolve(results[fn]);
    },
  };
}

function claims(
  state: "started" | "replay",
  body: unknown = null,
): IdempotencyClaims & { readonly log: string[] } {
  const log: string[] = [];

  return {
    log,
    begin: () => AsyncResult.ok({ state, status: 200, body, holder: "holder" }),
    complete: () => {
      log.push("complete");

      return AsyncResult.ok(true);
    },
    release: () => {
      log.push("release");

      return AsyncResult.ok(true);
    },
  };
}

const CONNECTION = {
  id: "c1",
  organizationId: "org-1",
  provider: "acme",
  name: "default",
  status: "active",
  hasCredential: true,
  scopes: [],
  settings: {},
  conflictPolicy: {},
  counts: {},
  createdAt: AT,
  updatedAt: AT,
};

describe("sync write safety", () => {
  it("sends the updatedAt you read as expectedVersion", async () => {
    const t = transport({
      connect_sync: CONNECTION,
      set_sync_connection_status: CONNECTION,
    });

    const sync = createSync({ transport: t, tenant: "org-1" });
    const connection = await sync.connect({ provider: "acme" }).orThrow();

    await sync
      .connect({ provider: "acme", expectedVersion: connection.updatedAt })
      .orThrow();
    await sync
      .setStatus({
        id: "c1",
        status: "paused",
        expectedVersion: connection.updatedAt,
      })
      .orThrow();

    expect(t.calls[0]?.[1]).not.toHaveProperty("expected_version");
    expect(t.calls[1]?.[1]["expected_version"]).toBe(AT);
    expect(t.calls[2]?.[1]["expected_version"]).toBe(AT);
  });

  it("connects once per idempotencyKey and replays the first result", async () => {
    const t = transport({ connect_sync: CONNECTION });
    const started = claims("started");

    await createSync({ transport: t, tenant: "org-1", idempotency: started })
      .connect({ provider: "acme", idempotencyKey: "k1" })
      .orThrow();

    expect(t.calls).toHaveLength(1);
    expect(started.log).toEqual(["complete"]);

    const replay = transport({});

    const connection = await createSync({
      transport: replay,
      tenant: "org-1",
      idempotency: claims("replay", CONNECTION),
    })
      .connect({ provider: "acme", idempotencyKey: "k1" })
      .orThrow();

    expect(connection.id).toBe("c1");
    expect(replay.calls).toHaveLength(0);
  });
});
