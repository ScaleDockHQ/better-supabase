import { describe, expect, it } from "vitest";

import type { IdempotencyClaims } from "../../../src/core/idempotent-write.ts";

import { createRowScopes } from "../../../src/blocks/row-scopes/index.ts";
import { AsyncResult } from "../../../src/core/result.ts";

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
    begin: () => AsyncResult.ok({ state, status: 200, body, holder: "h" }),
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

const ROW = {
  id: "s1",
  organizationId: "org",
  userId: "u1",
  kind: "branch",
  valueId: "b1",
  appliesTo: null,
  isDefault: false,
  createdBy: null,
  createdAt: "2026-01-01T00:00:00Z",
};

const INPUT = {
  organizationId: "org",
  userId: "u1",
  kind: "branch",
  valueId: "b1",
  idempotencyKey: "k1",
} as const;

describe("row-scopes write safety", () => {
  it("claims the key of an assignment", async () => {
    const claimed = claims("started");
    const t = transport({ assign_row_scope: ROW });
    const scopes = createRowScopes({ transport: t, idempotency: claimed });

    await scopes.assign(INPUT).orThrow();

    expect(claimed.log).toEqual(["complete"]);
    expect(t.calls).toHaveLength(1);
  });

  it("answers a replay without calling the database", async () => {
    const t = transport({});

    const scopes = createRowScopes({
      transport: t,
      idempotency: claims("replay", ROW),
    });

    expect((await scopes.assign(INPUT).orThrow()).id).toBe("s1");
    expect(t.calls).toHaveLength(0);
  });

  it("refuses a key without the idempotency option", async () => {
    const scopes = createRowScopes({ transport: transport({}) });

    expect((await scopes.assign(INPUT)).ok).toBe(false);
  });
});
