import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { Result } from "../../src/core/result.ts";
import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { createContacts } from "../../src/blocks/contacts/index.ts";
import {
  createFinancing,
  sqlTransport,
} from "../../src/blocks/financing/index.ts";
import { money } from "../../src/commerce/money.ts";
import { withBlockSubjects } from "../../src/config/block-subjects.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const MODULES = [
  "organizations",
  "outbox",
  "audit",
  "subjects",
  "relations",
  "contacts",
  "assets",
  "ledger",
  "financing",
];

const layout: BlockSqlLayout = {
  subjects: withBlockSubjects({}, ["contacts"], {}),
};

const hint = (result: Result<unknown>): string =>
  result.ok ? "ok" : (result.error.hint ?? result.error.message);

const day = (text: string): Temporal.PlainDate => Temporal.PlainDate.from(text);

const eur = (amount: bigint) => money(amount, "EUR");

const sum = (values: readonly bigint[]): bigint =>
  values.reduce((total, value) => total + value, 0n);

describe.skipIf(!live)("financing", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("schedules a hire purchase with a balloon, posts installments and settles early", async () => {
    const s = await BlockSession.open(pool);

    try {
      const owner = await s.user("owner");
      const ada = await s.user("ada");
      await s.install(MODULES, layout);
      const tenant = await s.organization(owner, { member: ada });
      const transport = sqlTransport(s.sql);
      const financing = createFinancing({ transport, tenant });

      await s.as(owner);

      const buyer = await createContacts({ transport })
        .saveCompany({ organizationId: tenant, input: { name: "Farm" } })
        .orThrow();

      const tractor = await s.value<{ id: string }>(
        "better_supabase.create_asset($1, 'tractor', 'Tractor T7')",
        [tenant],
      );

      const flat = await financing
        .quote({
          price: eur(120_000n),
          annualRateBps: 0,
          termMonths: 12,
          firstDueOn: day("2027-02-01"),
        })
        .orThrow();

      expect(flat.payment).toEqual(eur(10_000n));
      expect(flat.totalInterest).toEqual(eur(0n));
      expect(flat.installments.at(-1)?.dueOn).toEqual(day("2028-01-01"));

      const terms = {
        kind: "hire_purchase" as const,
        price: eur(3_000_000n),
        downPayment: eur(500_000n),
        fees: eur(25_000n),
        annualRateBps: 599,
        termMonths: 36,
        balloon: eur(1_000_000n),
        startsOn: day("2027-01-15"),
        firstDueOn: day("2027-02-15"),
      };

      expect(
        await financing
          .create({ ...terms, party: { type: "company", id: buyer.id } })
          .then(hint),
      ).toBe("FINANCING_ASSET_INVALID");

      const draft = await financing
        .create({
          ...terms,
          assetId: tractor.id,
          party: { type: "company", id: buyer.id },
        })
        .orThrow();

      expect(draft).toMatchObject({
        status: "draft",
        principal: eur(2_525_000n),
        title: "Tractor T7 hire purchase",
      });

      const schedule = await financing.installments(draft.id).orThrow();
      const regular = schedule.filter((item) => item.kind === "regular");

      expect(schedule).toHaveLength(37);
      expect(regular.at(-1)?.balanceAfter).toEqual(eur(1_000_000n));
      expect(schedule.at(-1)).toMatchObject({
        kind: "balloon",
        amount: eur(1_000_000n),
        balanceAfter: eur(0n),
      });
      expect(sum(schedule.map((item) => item.principal.amount))).toBe(
        2_525_000n,
      );
      // The first month's interest is 5.99% / 12 of the amount financed.
      expect(schedule[0]?.interest).toEqual(eur(12_604n));
      expect(schedule[0]?.amount).toEqual(draft.payment);

      await financing.activate({ agreementId: draft.id }).orThrow();

      expect(
        await financing
          .postDueInstallments({ through: day("2027-04-20") })
          .orThrow(),
      ).toBe(3);
      expect(
        await financing
          .postDueInstallments({ through: day("2027-04-20") })
          .orThrow(),
      ).toBe(0);

      const posted = await financing.get(draft.id).orThrow();
      const firstThree = schedule.slice(0, 3);

      expect(posted.balanceDue.amount).toBe(
        sum(firstThree.map((item) => item.amount.amount)),
      );
      expect(posted.outstandingPrincipal).toEqual(firstThree[2]?.balanceAfter);
      expect(posted.nextDue?.dueOn).toEqual(day("2027-05-15"));

      await financing
        .recordPayment({
          agreementId: draft.id,
          payment: { amount: posted.balanceDue, reference: "sepa-1" },
        })
        .orThrow();

      // On 2027-05-30 the May installment is due and 15 days have accrued.
      const payoff = await financing
        .payoff({
          agreementId: draft.id,
          on: day("2027-05-30"),
          fee: eur(10_000n),
        })
        .orThrow();

      expect(payoff.arrears).toEqual(schedule[3]?.amount);
      expect(payoff.outstandingPrincipal).toEqual(schedule[3]?.balanceAfter);
      expect(payoff.accruedInterest.amount).toBeGreaterThan(0n);
      expect(payoff.total.amount).toBe(
        payoff.arrears.amount +
          payoff.outstandingPrincipal.amount +
          payoff.accruedInterest.amount +
          10_000n,
      );

      await s.as(ada);

      expect(await financing.get(draft.id).then(hint)).toBe("ok");
      expect(await financing.settle({ agreementId: draft.id }).then(hint)).toBe(
        "FINANCING_AGREEMENT_NOT_FOUND",
      );

      await s.as(owner);

      const settled = await financing
        .settle({
          agreementId: draft.id,
          on: day("2027-05-30"),
          fee: eur(10_000n),
        })
        .orThrow();

      expect(settled).toMatchObject({
        status: "settled",
        outstandingPrincipal: eur(0n),
        balanceDue: payoff.total,
      });
      expect(settled.nextDue).toBeUndefined();

      const after = await financing.installments(draft.id).orThrow();

      expect(after.filter((item) => item.status === "posted")).toHaveLength(4);
      expect(after.filter((item) => item.status === "cancelled")).toHaveLength(
        33,
      );

      const events = await s.rows<{ type: string }>(
        "select type from better_supabase.outbox_events where tenant_id = $1 and type like 'financing_agreement.%' order by position",
        [tenant],
      );

      expect(events.map((event) => event.type)).toEqual([
        "financing_agreement.created",
        "financing_agreement.activated",
        "financing_agreement.charged",
        "financing_agreement.charged",
        "financing_agreement.charged",
        "financing_agreement.paid",
        "financing_agreement.charged",
        "financing_agreement.settled",
      ]);
    } finally {
      await s.close();
    }
  });

  it("ends an operating lease with the asset returned and excess usage charged", async () => {
    const s = await BlockSession.open(pool);

    try {
      const owner = await s.user("owner");
      await s.install(MODULES, layout);
      const tenant = await s.organization(owner);
      const transport = sqlTransport(s.sql);
      const financing = createFinancing({ transport, tenant });

      await s.as(owner);

      const driver = await createContacts({ transport })
        .saveCompany({ organizationId: tenant, input: { name: "Courier" } })
        .orThrow();

      const van = await s.value<{ id: string }>(
        "better_supabase.create_asset($1, 'van', 'Van 1')",
        [tenant],
      );

      const lease = await financing
        .create({
          kind: "operating_lease",
          assetId: van.id,
          party: { type: "company", id: driver.id },
          price: eur(4_000_000n),
          annualRateBps: 450,
          termMonths: 24,
          balloon: eur(2_000_000n),
          usageAllowance: 15_000,
          usageUnit: "km",
          excessPrice: eur(10n),
          startsOn: day("2027-01-01"),
        })
        .orThrow();

      const schedule = await financing.installments(lease.id).orThrow();

      // A lease keeps its residual off the schedule.
      expect(schedule).toHaveLength(24);
      expect(schedule.at(-1)?.balanceAfter).toEqual(eur(2_000_000n));

      await financing
        .activate({ agreementId: lease.id, startMeter: 10 })
        .orThrow();

      expect(
        await financing
          .complete({ agreementId: lease.id, endMeter: 31_010 })
          .then(hint),
      ).toBe("FINANCING_AGREEMENT_STATUS_INVALID");

      expect(
        await financing
          .postDueInstallments({ through: day("2029-01-01") })
          .orThrow(),
      ).toBe(24);

      // 31 000 km over two years is 1 000 km past 2 x 15 000.
      const ended = await financing
        .complete({ agreementId: lease.id, endMeter: 31_010 })
        .orThrow();

      expect(ended).toMatchObject({
        status: "completed",
        endReason: "Returned",
        outstandingPrincipal: eur(0n),
      });
      expect(ended.balanceDue.amount).toBe(
        sum(schedule.map((item) => item.amount.amount)) + 10_000n,
      );
    } finally {
      await s.close();
    }
  });
});
