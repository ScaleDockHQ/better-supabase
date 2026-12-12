import { describe, expect, it } from "vitest";

import type { IdempotencyClaims } from "../../../src/core/idempotent-write.ts";

import { createCampaigns } from "../../../src/blocks/campaigns/index.ts";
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
  id: "c1",
  organizationId: "org",
  key: "spring",
  name: "Spring",
  channel: "email",
  status: "draft",
  segmentId: null,
  subjectType: null,
  subjectLine: null,
  bodyText: null,
  bodyHtml: null,
  templateId: null,
  consentPurpose: "marketing_email",
  throttlePerMinute: 60,
  scheduledAt: null,
  launchedAt: null,
  completedAt: null,
  recipientCount: 0,
  createdBy: null,
  createdAt: "2026-01-01T00:00:00Z",
  updatedAt: "2026-01-01T00:00:00Z",
};

describe("campaigns write safety", () => {
  it("claims the key of an upsert and stores the raw response", async () => {
    const claimed = claims("started");
    const t = transport({ upsert_campaign: ROW });
    const campaigns = createCampaigns({ transport: t, idempotency: claimed });

    await campaigns
      .upsert({
        organizationId: "org",
        campaign: { name: "Spring" },
        idempotencyKey: "k1",
      })
      .orThrow();

    expect(claimed.log).toEqual(["complete"]);
    expect(t.calls).toHaveLength(1);
  });

  it("answers a replay without calling the database", async () => {
    const t = transport({});

    const campaigns = createCampaigns({
      transport: t,
      idempotency: claims("replay", ROW),
    });

    const replayed = await campaigns
      .upsert({
        organizationId: "org",
        campaign: { name: "Spring" },
        idempotencyKey: "k1",
      })
      .orThrow();

    expect(replayed.id).toBe("c1");
    expect(t.calls).toHaveLength(0);
  });

  it("refuses a key without the idempotency option", async () => {
    const campaigns = createCampaigns({ transport: transport({}) });

    const result = await campaigns.upsert({
      organizationId: "org",
      campaign: { name: "Spring" },
      idempotencyKey: "k1",
    });

    expect(result.ok).toBe(false);
  });
});
