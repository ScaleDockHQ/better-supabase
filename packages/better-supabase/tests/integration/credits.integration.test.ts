import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import { createCredits, sqlTransport } from "../../src/blocks/credits/index.ts";
import { createUsage } from "../../src/blocks/usage/index.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

describe.skipIf(!live)("credits", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("prices usage, spends the expiring grant first and refuses a shortfall", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "usage", "outbox", "credits"]);
      await s.clear([
        "better_supabase.credit_rates",
        "better_supabase.credit_allowances",
        "better_supabase.usage_quotas",
      ]);
      const owner = await s.user("owner");
      const outsider = await s.user("outsider");
      const organization = await s.organization(owner);
      const transport = sqlTransport(s.sql);
      const credits = createCredits({ transport, tenant: organization });
      const usage = createUsage({ transport });

      await s.service();
      await credits
        .setRate({ meter: "ai.tokens", credits: 2, per: 1000, unit: "token" })
        .orThrow();
      await credits.setRate({ meter: "exports", credits: 5 }).orThrow();
      await credits.grant({ amount: 100, requestKey: "pack-1" }).orThrow();
      await credits
        .grant({
          amount: 10,
          expiresAt: Temporal.Now.instant().add({ hours: 24 }),
        })
        .orThrow();
      await credits.setThreshold({ threshold: 95 }).orThrow();

      await s.asRole(owner);

      const estimate = await credits
        .estimate([
          { meter: "ai.tokens", quantity: 2500 },
          { meter: "exports" },
        ])
        .orThrow();

      expect(estimate).toMatchObject({ total: 10, balance: 110, status: "ok" });

      const spent = await credits
        .spend({
          actions: [{ meter: "exports", quantity: 3 }],
          idempotencyKey: "run-1",
        })
        .orThrow();

      expect(spent).toMatchObject({ total: 15, recorded: true, balance: 95 });

      // Recording usage through the usage block pays for it too.
      await usage
        .record({
          organizationId: organization,
          meter: "ai.tokens",
          quantity: 1500,
        })
        .orThrow();

      const balance = await credits.balance().orThrow();

      expect(balance.balance).toBe(92);
      expect(balance.low).toBe(true);
      expect(balance.meters.map((meter) => meter.meter).toSorted()).toEqual([
        "ai.tokens",
        "exports",
      ]);
      expect(
        (await credits.grants({ includeClosed: true }).orThrow()).find(
          (grant) => grant.amount === 10,
        )?.status,
      ).toBe("exhausted");

      const refused = await credits.spend({
        actions: [{ meter: "exports", quantity: 100 }],
      });

      expect(refused).toMatchObject({
        ok: false,
        error: {
          kind: "quota_exceeded",
          status: 429,
          hint: "CREDITS_INSUFFICIENT",
        },
      });
      expect(
        await credits.check([{ meter: "exports", quantity: 100 }]),
      ).toMatchObject({ ok: false, error: { kind: "quota_exceeded" } });

      const granted = await credits.grant({ amount: 1000 });

      expect(granted).toMatchObject({
        ok: false,
        error: { hint: "CREDITS_FORBIDDEN" },
      });

      await s.asRole(outsider);

      expect(await credits.balance()).toMatchObject({
        ok: false,
        error: { hint: "CREDITS_FORBIDDEN" },
      });
      expect(
        await s.value<number>(
          "(select count(*)::integer from better_supabase.credit_grants)",
        ),
      ).toBe(0);

      await s.service();

      expect(
        await s.value<number>(
          `(select count(*)::integer from better_supabase.outbox_events
             where type = 'credit_account.low_balance_reached')`,
        ),
      ).toBe(1);
    } finally {
      await s.close();
    }
  });
});
