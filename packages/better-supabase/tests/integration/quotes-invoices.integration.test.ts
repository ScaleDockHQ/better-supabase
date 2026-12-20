import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { Result } from "../../src/core/result.ts";
import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { createContacts } from "../../src/blocks/contacts/index.ts";
import { createDeals } from "../../src/blocks/deals/index.ts";
import { createInvoices } from "../../src/blocks/invoices/index.ts";
import { createQuotes } from "../../src/blocks/quotes/index.ts";
import { createRelations } from "../../src/blocks/relations/index.ts";
import { money } from "../../src/commerce/money.ts";
import { withBlockSubjects } from "../../src/config/block-subjects.ts";
import { sqlTransport } from "../../src/core/block-transport.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();
const eur = (amount: bigint) => money(amount, "EUR");

const MODULES = [
  "organizations",
  "outbox",
  "subjects",
  "relations",
  "contacts",
  "pipelines",
  "deals",
  "quotes",
  "invoices",
];

const layout: BlockSqlLayout = {
  subjects: {
    ...withBlockSubjects({}, ["contacts", "deals"], {}),
    quote: {
      table: "better_supabase.quotes",
      idType: "uuid",
      tenant: "tenant_id",
    },
    invoice: {
      table: "better_supabase.invoices",
      idType: "uuid",
      tenant: "tenant_id",
    },
  },
};

const hint = (result: Result<unknown>): string =>
  result.ok ? "ok" : (result.error.hint ?? result.error.message);

describe.skipIf(!live)("quotes and invoices", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("turns a deal into a quote the customer accepts, then a deposit and a final invoice", async () => {
    const s = await BlockSession.open(pool);

    try {
      const owner = await s.user("owner");
      const rep = await s.user("rep");
      await s.install(MODULES, layout);
      const org = await s.organization(owner, { member: rep });
      const transport = sqlTransport(s.sql);
      const quotes = createQuotes({ transport });
      const invoices = createInvoices({ transport });

      await s.as(rep);

      const acme = await createContacts({ transport })
        .saveCompany({ organizationId: org, input: { name: "Acme" } })
        .orThrow();

      const deal = await createDeals({ transport })
        .create({
          organizationId: org,
          input: {
            name: "Rollout",
            closeOn: Temporal.PlainDate.from("2026-12-01"),
            amount: eur(1_000_000n),
            company: { type: "company", id: acme.id },
          },
        })
        .orThrow();

      const quote = await quotes.fromDeal(deal.id).orThrow();

      expect(quote).toMatchObject({
        identifier: "Q-1",
        status: "draft",
        origin: { type: "deal", id: deal.id },
        company: { type: "company", id: acme.id },
      });
      expect(quote.lines).toEqual([
        expect.objectContaining({
          description: "Rollout",
          unitAmount: eur(1_000_000n),
        }),
      ]);
      expect((await quotes.fromDeal(deal.id).orThrow()).id).toBe(quote.id);

      await quotes
        .setLines({
          quoteId: quote.id,
          lines: [
            {
              description: "Licences",
              quantity: 10,
              unitAmount: eur(100_000n),
              taxRateBps: 2100,
            },
            {
              description: "Setup",
              unitAmount: eur(50_000n),
              discountBps: 2000,
              taxRateBps: 2100,
            },
          ],
        })
        .orThrow();

      const { quote: sent, token } = await quotes
        .send({ quoteId: quote.id })
        .orThrow();

      expect(sent.status).toBe("sent");
      expect(
        hint(
          await quotes.setLines({
            quoteId: quote.id,
            lines: [{ description: "x", unitAmount: eur(1n) }],
          }),
        ),
      ).toBe("LINES_RECORD_INVALID");

      await s.as("anon");
      const seen = await quotes.view(token).orThrow();

      expect(seen).toMatchObject({
        identifier: "Q-1",
        status: "viewed",
        totals: {
          subtotal: eur(1_040_000n),
          taxTotal: eur(218_400n),
          total: eur(1_258_400n),
        },
      });
      expect(hint(await quotes.view("nope"))).toBe("QUOTE_LINK_INVALID");
      expect(
        (
          await quotes
            .respond({
              token,
              decision: "changes_requested",
              answer: { name: "Els", note: "Fewer licences" },
            })
            .orThrow()
        ).status,
      ).toBe("changes_requested");

      await s.as(rep);
      const revised = await quotes.revise({ quoteId: quote.id }).orThrow();

      expect(revised).toMatchObject({
        identifier: "Q-1",
        id: quote.id,
        revision: 2,
        status: "draft",
      });
      expect(revised.lines).toHaveLength(2);

      const { token: token2 } = await quotes
        .send({ quoteId: revised.id })
        .orThrow();

      await s.as("anon");

      expect(
        hint(
          await quotes.respond({
            token,
            decision: "accepted",
            answer: { name: "Els" },
          }),
        ),
      ).toBe("QUOTE_LINK_INVALID");
      expect(
        (
          await quotes
            .respond({
              token: token2,
              decision: "accepted",
              answer: { name: "Els Jansen" },
            })
            .orThrow()
        ).status,
      ).toBe("accepted");

      await s.as(rep);

      expect(hint(await invoices.fromQuote({ quoteId: revised.id }))).toBe(
        "INVOICE_ORIGIN_NOT_FOUND",
      );

      await s.as(owner);

      const deposit = await invoices
        .fromQuote({ quoteId: revised.id, depositBps: 3000 })
        .orThrow();

      expect(deposit).toMatchObject({
        status: "draft",
        depositBps: 3000,
        totals: {
          subtotal: eur(312_000n),
          taxTotal: eur(65_520n),
          total: eur(377_520n),
        },
      });

      const issuedDeposit = await invoices
        .issue({
          invoiceId: deposit.id,
          issuedOn: Temporal.PlainDate.from("2026-10-15"),
        })
        .orThrow();

      expect(issuedDeposit).toMatchObject({
        identifier: "INV-1",
        status: "issued",
        dueOn: Temporal.PlainDate.from("2026-11-14"),
      });

      const final = await invoices.fromQuote({ quoteId: revised.id }).orThrow();

      expect(final.totals).toMatchObject({
        subtotal: eur(728_000n),
        taxTotal: eur(152_880n),
        total: eur(880_880n),
      });
      expect(
        (await invoices.fromQuote({ quoteId: revised.id }).orThrow()).id,
      ).toBe(final.id);

      const issuedFinal = await invoices
        .issue({ invoiceId: final.id })
        .orThrow();

      expect(issuedFinal.identifier).toBe("INV-2");

      const partly = await invoices
        .recordPayment({
          invoiceId: issuedFinal.id,
          payment: { amount: eur(500_000n), reference: "bank-1" },
        })
        .orThrow();

      expect(partly).toMatchObject({
        status: "partially_paid",
        balance: eur(380_880n),
      });
      expect(
        (
          await invoices
            .recordPayment({
              invoiceId: issuedFinal.id,
              payment: { amount: eur(500_000n), reference: "bank-1" },
            })
            .orThrow()
        ).paidTotal,
      ).toEqual(eur(500_000n));
      expect(
        hint(
          await invoices.recordPayment({
            invoiceId: issuedFinal.id,
            payment: { amount: eur(-500_001n) },
          }),
        ),
      ).toBe("INVOICE_REFUND_TOO_LARGE");

      const refund = { amount: eur(-500_000n), reference: "refund-1" };

      expect(
        (
          await invoices
            .recordPayment({ invoiceId: issuedFinal.id, payment: refund })
            .orThrow()
        ).paidTotal,
      ).toEqual(eur(0n));
      expect(
        (
          await invoices
            .recordPayment({ invoiceId: issuedFinal.id, payment: refund })
            .orThrow()
        ).paidTotal,
      ).toEqual(eur(0n));
      expect(
        (
          await invoices
            .recordPayment({
              invoiceId: issuedFinal.id,
              payment: { amount: eur(500_000n), reference: "bank-2" },
            })
            .orThrow()
        ).paidTotal,
      ).toEqual(eur(500_000n));

      const credit = await invoices
        .credit({
          invoiceId: issuedFinal.id,
          lines: [{ description: "Goodwill", unitAmount: eur(80_880n) }],
        })
        .orThrow();

      expect(credit).toMatchObject({
        kind: "credit_note",
        originalId: issuedFinal.id,
        status: "draft",
      });
      expect(
        (await invoices.issue({ invoiceId: credit.id }).orThrow()).identifier,
      ).toBe("CN-1");

      const paid = await invoices
        .recordPayment({
          invoiceId: issuedFinal.id,
          payment: { amount: eur(300_000n) },
        })
        .orThrow();

      expect(paid).toMatchObject({
        status: "paid",
        balance: eur(0n),
        creditedTotal: eur(80_880n),
      });
      expect(
        hint(
          await invoices
            .credit({
              invoiceId: issuedFinal.id,
              lines: [{ description: "x", unitAmount: eur(100_000_000n) }],
            })
            .then(async (r) =>
              r.ok ? invoices.issue({ invoiceId: r.data.id }) : r,
            ),
        ),
      ).toBe("INVOICE_CREDIT_TOO_LARGE");

      const aging = await invoices
        .aging({
          organizationId: org,
          currency: "EUR",
          asOf: Temporal.PlainDate.from("2026-12-20"),
        })
        .orThrow();

      expect(aging).toMatchObject({
        days31To60: eur(377_520n),
        outstanding: eur(377_520n),
        overdueCount: 1,
      });

      await s.as(rep);

      expect(hint(await invoices.void({ invoiceId: issuedDeposit.id }))).toBe(
        "INVOICE_FORBIDDEN",
      );

      await s.as(owner);

      const written = await invoices
        .writeOff({ invoiceId: issuedDeposit.id })
        .orThrow();

      expect(written.status).toBe("uncollectible");

      await s.as(owner);

      const lineage = await createRelations({ transport, tenant: org })
        .lineage({ type: "quote", id: quote.id })
        .orThrow();

      expect(lineage.origins).toEqual([
        expect.objectContaining({ type: "deal", id: deal.id }),
      ]);
    } finally {
      await s.close();
    }
  });

  it("rounds line totals half away from zero in numeric, past 2^53", async () => {
    const s = await BlockSession.open(pool);

    try {
      const owner = await s.user("owner");
      await s.install(MODULES, layout);
      const org = await s.organization(owner);
      const transport = sqlTransport(s.sql);
      const quotes = createQuotes({ transport });
      const invoices = createInvoices({ transport });
      await s.as(owner);

      const large = 9_007_199_254_740_993n;

      const invoice = await invoices
        .create({
          organizationId: org,
          input: { title: "Precision" },
          lines: [
            { description: "Half", unitAmount: eur(1n), taxRateBps: 5000 },
            { description: "Hours", quantity: 1.2345, unitAmount: eur(1999n) },
            { description: "Large", unitAmount: eur(large) },
          ],
        })
        .orThrow();

      expect(invoice.totals).toMatchObject({
        subtotal: eur(1n + 2468n + large),
        taxTotal: eur(1n),
        total: eur(2n + 2468n + large),
      });

      const quote = await quotes
        .create({
          organizationId: org,
          input: {
            title: "Large",
            validUntil: Temporal.Now.plainDateISO().add({ days: 30 }),
          },
          lines: [{ description: "Large", unitAmount: eur(large) }],
        })
        .orThrow();

      const { token } = await quotes.send({ quoteId: quote.id }).orThrow();
      await s.as("anon");
      await quotes
        .respond({ token, decision: "accepted", answer: { name: "Els" } })
        .orThrow();
      await s.as(owner);

      const deposit = await invoices
        .fromQuote({ quoteId: quote.id, depositBps: 3000 })
        .orThrow();

      expect(deposit.totals.subtotal).toEqual(eur(2_702_159_776_422_298n));
    } finally {
      await s.close();
    }
  });

  it("writes and reads the line table's extra columns from each line's fields", async () => {
    const s = await BlockSession.open(pool);

    try {
      const owner = await s.user("owner");
      await s.install(MODULES, {
        ...layout,
        modules: {
          quotes: {
            options: {
              lineExtraColumns: { sku: "text", hours: "integer default 1" },
            },
          },
        },
      });
      const org = await s.organization(owner);
      const quotes = createQuotes({ transport: sqlTransport(s.sql) });
      await s.as(owner);

      const quote = await quotes
        .create({
          organizationId: org,
          input: { title: "Fields" },
          lines: [
            {
              description: "Setup",
              unitAmount: eur(100n),
              fields: { sku: "S-1" },
            },
            { description: "Hours", unitAmount: eur(50n) },
          ],
        })
        .orThrow();

      expect(quote.lines.map((line) => line.fields)).toEqual([
        { sku: "S-1", hours: 1 },
        { sku: null, hours: 1 },
      ]);
    } finally {
      await s.close();
    }
  });

  it("voids drafts, expires sent quotes and refuses quotes that aren't accepted", async () => {
    const s = await BlockSession.open(pool);

    try {
      const owner = await s.user("owner");
      await s.install(MODULES, layout);
      const org = await s.organization(owner);
      const transport = sqlTransport(s.sql);
      const quotes = createQuotes({ transport });
      const invoices = createInvoices({ transport });
      await s.as(owner);

      const quote = await quotes
        .create({
          organizationId: org,
          input: {
            title: "Old offer",
            validUntil: Temporal.PlainDate.from("2020-01-01"),
          },
          lines: [{ description: "x", unitAmount: eur(100n) }],
        })
        .orThrow();

      expect(hint(await invoices.fromQuote({ quoteId: quote.id }))).toBe(
        "INVOICE_QUOTE_NOT_ACCEPTED",
      );

      const { token } = await quotes.send({ quoteId: quote.id }).orThrow();
      await s.as("anon");

      expect(
        (
          await quotes
            .respond({ token, decision: "accepted", answer: { name: "Late" } })
            .orThrow()
        ).status,
      ).toBe("expired");

      await s.as(owner);

      expect(
        hint(
          await quotes.send({
            quoteId: (
              await quotes
                .create({ organizationId: org, input: { title: "Empty" } })
                .orThrow()
            ).id,
          }),
        ),
      ).toBe("QUOTE_EMPTY");

      const other = await quotes
        .create({
          organizationId: org,
          input: {
            title: "Other",
            validUntil: Temporal.PlainDate.from("2020-01-01"),
          },
          lines: [{ description: "x", unitAmount: eur(1n) }],
        })
        .orThrow();

      await quotes.send({ quoteId: other.id }).orThrow();
      await s.service();

      expect(await quotes.expire().orThrow()).toBe(1);

      await s.as(owner);

      const draft = await invoices
        .create({
          organizationId: org,
          input: { title: "Mistake" },
          lines: [{ description: "x", unitAmount: eur(5n) }],
        })
        .orThrow();

      const voided = await invoices
        .void({ invoiceId: draft.id, reason: "Duplicate" })
        .orThrow();

      expect(voided).toMatchObject({ status: "void", voidReason: "Duplicate" });
      expect(voided.identifier).toBeUndefined();

      const next = await invoices
        .issue({
          invoiceId: (
            await invoices
              .create({
                organizationId: org,
                input: { title: "Real" },
                lines: [{ description: "x", unitAmount: eur(5n) }],
              })
              .orThrow()
          ).id,
        })
        .orThrow();

      expect(next.identifier).toBe("INV-1");

      const sqlHint = async (sql: string, params: unknown[]) => {
        await s.client.query("savepoint probe");

        try {
          await s.client.query(sql, params);

          return "none";
        } catch (error) {
          return error instanceof Error && "hint" in error
            ? error.hint
            : "none";
        } finally {
          await s.client.query("rollback to savepoint probe");
        }
      };

      const open = await invoices
        .create({
          organizationId: org,
          input: { title: "Open" },
          lines: [{ description: "x", unitAmount: eur(5n) }],
        })
        .orThrow();

      expect(
        await sqlHint(
          "select better_supabase.set_invoice_lines($1, $2::jsonb)",
          [
            open.id,
            JSON.stringify([
              { description: "x", unitAmount: "5", currency: "USD" },
            ]),
          ],
        ),
      ).toBe("LINES_CURRENCY");
      expect(
        await sqlHint(
          "select better_supabase.record_invoice_payment($1, 1, 'USD', null, null, null)",
          [next.id],
        ),
      ).toBe("INVOICE_CURRENCY_MISMATCH");
      expect(
        hint(
          await invoices.recordPayment({
            invoiceId: draft.id,
            payment: { amount: eur(1n) },
          }),
        ),
      ).toBe("INVOICE_NOT_PAYABLE");
    } finally {
      await s.close();
    }
  });
});
