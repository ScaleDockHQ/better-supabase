import { Pool } from "pg";
import { Temporal } from "temporal-polyfill";
import { afterAll, describe, expect, it } from "vitest";

import type { Result } from "../../src/core/result.ts";

import { createContacts } from "../../src/blocks/contacts/index.ts";
import { createInvoices } from "../../src/blocks/invoices/index.ts";
import { money } from "../../src/commerce/money.ts";
import { withBlockSubjects } from "../../src/config/block-subjects.ts";
import { sqlTransport } from "../../src/core/block-transport.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();
const eur = (amount: bigint) => money(amount, "EUR");

const hint = (result: Result<unknown>): string =>
  result.ok ? "ok" : (result.error.hint ?? result.error.message);

describe.skipIf(!live)("invoice collections", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  const issued = async (s: BlockSession, count: number) => {
    const owner = await s.user("owner");
    const outsider = await s.user("outsider");
    await s.install(["organizations", "subjects", "contacts", "invoices"], {
      subjects: withBlockSubjects({}, ["contacts"], {}),
    });
    const org = await s.organization(owner);
    await s.organization(outsider);
    const transport = sqlTransport(s.sql);
    const invoices = createInvoices({ transport });
    await s.as(owner);

    const { id: party } = await createContacts({ transport })
      .saveCompany({
        organizationId: org,
        input: { name: "Collections customer" },
      })
      .orThrow();

    const list = [];

    for (let index = 0; index < count; index += 1) {
      const draft = await invoices
        .create({
          organizationId: org,
          input: {
            title: `Retainer ${index + 1}`,
            company: { type: "company", id: party },
            termsDays: 10,
          },
          lines: [{ description: "Work", unitAmount: eur(1000n) }],
        })
        .orThrow();

      list.push(await invoices.issue({ invoiceId: draft.id }).orThrow());
    }

    return { owner, outsider, org, party, invoices, list };
  };

  it("splits a payment over invoices and keeps the rest as credit", async () => {
    const s = await BlockSession.open(pool);

    try {
      const { org, party, invoices, list } = await issued(s, 3);
      const [first, second, third] = list;

      const payment = await invoices
        .recordPartyPayment({
          organizationId: org,
          payment: {
            partyId: party,
            amount: eur(1500n),
            allocations: [
              { invoiceId: first!.id, amount: eur(1000n) },
              { invoiceId: second!.id, amount: eur(300n) },
            ],
            reference: "bank-1",
          },
        })
        .orThrow();

      expect(payment).toMatchObject({
        allocated: eur(1300n),
        credited: eur(200n),
        credit: eur(200n),
      });

      const replay = await invoices
        .recordPartyPayment({
          organizationId: org,
          payment: {
            partyId: party,
            amount: eur(1500n),
            allocations: [
              { invoiceId: first!.id, amount: eur(1000n) },
              { invoiceId: second!.id, amount: eur(300n) },
            ],
            reference: "bank-1",
          },
        })
        .orThrow();

      expect(replay.credit).toEqual(eur(200n));

      const paid = await invoices
        .applyPartyCredit({
          partyId: party,
          invoiceId: third!.id,
          amount: eur(200n),
        })
        .orThrow();

      expect(paid).toMatchObject({ balance: eur(800n) });
      expect(paid.payments.at(-1)?.method).toBe("credit");
      expect(
        await invoices
          .partyCredits({ organizationId: org, partyId: party })
          .orThrow(),
      ).toEqual([eur(0n)]);
      expect(
        hint(
          await invoices.applyPartyCredit({
            partyId: party,
            invoiceId: third!.id,
            amount: eur(1n),
          }),
        ),
      ).toBe("INVOICE_CREDIT_INSUFFICIENT");
    } finally {
      await s.close();
    }
  });

  it("moves what a credited invoice was paid to a new invoice", async () => {
    const s = await BlockSession.open(pool);

    try {
      const { outsider, owner, org, party, invoices, list } = await issued(
        s,
        3,
      );

      const [first, second, third] = list;

      expect(
        hint(
          await invoices.releaseOverpayment({
            invoiceId: first!.id,
            reference: "early",
          }),
        ),
      ).toBe("INVOICE_NOT_OVERPAID");

      const paid = await invoices
        .recordPayment({
          invoiceId: first!.id,
          payment: { amount: eur(1000n), reference: "pi_1", method: "stripe" },
        })
        .orThrow();

      const note = await invoices.credit({ invoiceId: first!.id }).orThrow();
      await invoices.issue({ invoiceId: note.id }).orThrow();

      await s.as(outsider);

      expect(
        hint(
          await invoices.releaseOverpayment({
            invoiceId: first!.id,
            reference: "stranger",
          }),
        ),
      ).toBe("INVOICE_NOT_FOUND");

      await s.as(owner);

      expect(
        hint(
          await invoices.releaseOverpayment({
            invoiceId: first!.id,
            reference: "too-much",
            amount: eur(1001n),
          }),
        ),
      ).toBe("INVOICE_CREDIT_TOO_LARGE");

      const release = {
        invoiceId: first!.id,
        reference: "correction-1",
        amount: eur(700n),
      };

      const released = await invoices.releaseOverpayment(release).orThrow();
      const again = await invoices.releaseOverpayment(release).orThrow();

      expect(released.balance).toEqual(eur(-300n));
      expect(again.balance).toEqual(eur(-300n));
      expect(released.payments.map((payment) => payment.id)).toContain(
        paid.payments[0]!.id,
      );

      const moved = released.payments.find(
        (payment) => payment.method === "credit",
      )!;

      await invoices
        .applyPartyCredit({
          partyId: party,
          invoiceId: second!.id,
          amount: eur(700n),
        })
        .orThrow();

      expect(hint(await invoices.reversePayment({ paymentId: moved.id }))).toBe(
        "INVOICE_CREDIT_INSUFFICIENT",
      );

      const refunded = await invoices
        .recordPayment({
          invoiceId: first!.id,
          payment: { amount: eur(-300n), reference: "re_1", method: "stripe" },
        })
        .orThrow();

      expect(refunded.balance).toEqual(eur(0n));

      const applied = (await invoices.get(second!.id).orThrow()).payments.find(
        (payment) => payment.method === "credit",
      )!;

      await invoices.reversePayment({ paymentId: applied.id }).orThrow();

      const undone = await invoices
        .reversePayment({ paymentId: moved.id })
        .orThrow();

      expect(undone.balance).toEqual(eur(-700n));
      expect(hint(await invoices.releaseOverpayment(release))).toBe(
        "INVOICE_PAYMENT_REVERSED",
      );
      expect(
        await invoices
          .partyCredits({ organizationId: org, partyId: party })
          .orThrow(),
      ).toEqual([eur(0n)]);
      expect(
        hint(
          await invoices.releaseOverpayment({
            invoiceId: third!.id,
            reference: "open",
          }),
        ),
      ).toBe("INVOICE_NOT_OVERPAID");
    } finally {
      await s.close();
    }
  });

  it("refuses to allocate credit under the reference of a party payment", async () => {
    const s = await BlockSession.open(pool);

    try {
      const { org, party, invoices, list } = await issued(s, 1);
      const [first] = list;

      await invoices
        .recordPartyPayment({
          organizationId: org,
          payment: {
            partyId: party,
            amount: eur(1000n),
            allocations: [{ invoiceId: first!.id, amount: eur(400n) }],
            reference: "bank-7",
          },
        })
        .orThrow();

      await expect(
        s.rows("select better_supabase.allocate_payment($1, $2, $3)", [
          org,
          JSON.stringify({
            partyId: party,
            source: "credit",
            currency: "EUR",
            reference: "bank-7",
          }),
          JSON.stringify([{ invoiceId: first!.id, amount: "600" }]),
        ]),
      ).rejects.toMatchObject({ hint: "INVOICE_ALLOCATION_REFERENCE_USED" });
    } finally {
      await s.close();
    }
  });

  it("keeps an imported payment on its invoice", async () => {
    const s = await BlockSession.open(pool);

    try {
      const { owner, invoices, list } = await issued(s, 1);
      const [first] = list;

      await s.service();
      await s.rows(
        "update better_supabase.invoices set paid_total = 600, status = 'partially_paid' where id = $1 returning id",
        [first!.id],
      );
      await s.as(owner);

      const paid = await invoices
        .recordPayment({
          invoiceId: first!.id,
          payment: { amount: eur(400n), reference: "rest", method: "bank" },
        })
        .orThrow();

      expect(paid.paidTotal).toEqual(eur(1000n));
      expect(paid.status).toBe("paid");

      const reversed = await invoices
        .reversePayment({ paymentId: paid.payments[0]!.id })
        .orThrow();

      expect(reversed.paidTotal).toEqual(eur(600n));
      expect(reversed.status).toBe("partially_paid");

      const note = await invoices.credit({ invoiceId: first!.id }).orThrow();
      await invoices.issue({ invoiceId: note.id }).orThrow();

      const credited = await invoices.get(first!.id).orThrow();

      expect(credited.paidTotal).toEqual(eur(600n));
      expect(
        hint(
          await invoices.releaseOverpayment({
            invoiceId: first!.id,
            reference: "imported",
          }),
        ),
      ).toBe("INVOICE_PAYMENT_IMPORTED");
    } finally {
      await s.close();
    }
  });

  it("raises overdue invoices through the dunning levels and pauses them", async () => {
    const s = await BlockSession.open(pool);

    try {
      const { owner, outsider, org, invoices, list } = await issued(s, 2);
      const [first, second] = list;

      await invoices
        .setDunningLevels({
          organizationId: org,
          levels: [
            { daysAfterDue: 7, templateKey: "reminder" },
            { daysAfterDue: 21, templateKey: "second", fee: 500n },
          ],
        })
        .orThrow();
      await invoices
        .pauseDunning({
          invoiceId: second!.id,
          until: Temporal.Now.plainDateISO("UTC").add({ days: 60 }),
          reason: "Disputed",
        })
        .orThrow();

      await s.asRole(owner);

      expect(hint(await invoices.runDunning())).not.toBe("ok");

      await s.service();
      const asOf = Temporal.Now.plainDateISO("UTC").add({ days: 20 });

      expect(
        await invoices.runDunning({ organizationId: org, asOf }).orThrow(),
      ).toBe(1);
      expect(
        await invoices.runDunning({ organizationId: org, asOf }).orThrow(),
      ).toBe(0);
      expect(
        await invoices
          .runDunning({ organizationId: org, asOf: asOf.add({ days: 14 }) })
          .orThrow(),
      ).toBe(1);

      await s.as(owner);

      const [raised] = await s.rows<{ dunning_level: number }>(
        "select dunning_level from better_supabase.invoices where id = $1",
        [first!.id],
      );

      expect(raised?.dunning_level).toBe(2);

      const charged = await invoices
        .pauseDunning({ invoiceId: first!.id, until: null })
        .orThrow();

      expect(charged.dunning).toMatchObject({ level: 2 });
      expect(charged.balance).toEqual(eur(1500n));

      await s.as(outsider);

      expect(hint(await invoices.dunningLevels(org))).toBe("INVOICE_FORBIDDEN");
    } finally {
      await s.close();
    }
  });
});
