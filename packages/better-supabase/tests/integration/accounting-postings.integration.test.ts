import { Pool } from "pg";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { TestUser } from "./block-session.ts";

import { createAccounting } from "../../src/blocks/accounting/index.ts";
import { createContacts } from "../../src/blocks/contacts/index.ts";
import { createDonations } from "../../src/blocks/donations/index.ts";
import { createExpenses } from "../../src/blocks/expenses/index.ts";
import { createInvoices } from "../../src/blocks/invoices/index.ts";
import { createLeases } from "../../src/blocks/leases/index.ts";
import { createTax } from "../../src/blocks/tax/index.ts";
import { money } from "../../src/commerce/money.ts";
import { withBlockSubjects } from "../../src/config/block-subjects.ts";
import { sqlTransport } from "../../src/core/block-transport.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();
const eur = (amount: bigint) => money(amount, "EUR");
const day = (text: string): Temporal.PlainDate => Temporal.PlainDate.from(text);

const MODULES = [
  "organizations",
  "outbox",
  "audit",
  "attachments",
  "approvals",
  "subjects",
  "relations",
  "contacts",
  "assets",
  "ledger",
  "catalog",
  "tax",
  "accounting",
  "invoices",
  "expenses",
  "inventory",
  "leases",
  "donations",
];

interface Booked {
  readonly status: string;
  readonly total: string;
}

describe.skipIf(!live)("accounting postings", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });
  let s: BlockSession;
  let owner: TestUser;
  let ada: TestUser;
  let tenant: string;

  const booked = async (
    sourceType: string,
    sourceId: string,
  ): Promise<Booked[]> => {
    await s.service();

    const rows = await s.rows<Booked>(
      `select e.status, coalesce((select sum(l.debit) from better_supabase.accounting_entry_lines l where l.entry_id = e.id), 0)::text as total
       from better_supabase.accounting_entries e
       where e.tenant_id = $1 and e.source_type = $2 and e.source_id = $3
       order by e.number, e.id`,
      [tenant, sourceType, sourceId],
    );

    await s.as(owner);

    return rows;
  };

  const reversals = async (sourceType: string): Promise<number> => {
    await s.service();

    const [row] = await s.rows<{ count: number }>(
      `select count(*)::integer as count from better_supabase.accounting_entries r
       join better_supabase.accounting_entries e on e.id = r.reverses_id
       where e.tenant_id = $1 and e.source_type = $2`,
      [tenant, sourceType],
    );

    await s.as(owner);

    return row?.count ?? 0;
  };

  beforeAll(async () => {
    s = await BlockSession.open(pool);
    owner = await s.user("owner");
    ada = await s.user("ada");
    await s.install(MODULES, {
      subjects: withBlockSubjects({}, ["contacts"], {}),
    });
    tenant = await s.organization(owner, { member: ada });
    await s.as(owner);

    const books = createAccounting({ transport: sqlTransport(s.sql) });
    await books
      .setup({ organizationId: tenant, input: { functionalCurrency: "EUR" } })
      .orThrow();
    await books
      .openFiscalYear({ organizationId: tenant, fiscalYear: 2026 })
      .orThrow();

    const accounts = (
      await books.accountPage({ organizationId: tenant, limit: 200 }).orThrow()
    ).items;

    await createTax({ transport: sqlTransport(s.sql), tenant })
      .saveCode({
        input: {
          code: "VAT21",
          name: "VAT 21%",
          type: "sales",
          rateBps: 2100,
          salesAccountId: accounts.find((account) => account.code === "2100")!
            .id,
          returnBoxes: ["1a"],
        },
      })
      .orThrow();
  });

  afterAll(async () => {
    await s.close();
    await pool.end();
  });

  it("books an issued invoice and its payment once, and reverses them on void", async () => {
    const transport = sqlTransport(s.sql);
    const invoices = createInvoices({ transport });
    const books = createAccounting({ transport });

    const draft = await invoices
      .create({
        organizationId: tenant,
        input: { title: "Work" },
        lines: [
          { description: "Work", unitAmount: eur(1000n), taxRateBps: 2100 },
        ],
      })
      .orThrow();

    expect(await booked("invoice", draft.id)).toEqual([]);

    const invoice = await invoices.issue({ invoiceId: draft.id }).orThrow();

    expect(await booked("invoice", invoice.id)).toEqual([
      { status: "posted", total: "1210" },
    ]);

    const again = await books
      .postSource({ sourceType: "invoice", sourceId: invoice.id })
      .orThrow();

    expect(again?.status).toBe("posted");
    expect(await booked("invoice", invoice.id)).toHaveLength(1);

    const today = Temporal.Now.plainDateISO("UTC");

    const report = await books
      .taxReport({
        organizationId: tenant,
        since: day("2026-01-01"),
        until: today,
      })
      .orThrow();

    expect(report.boxes).toEqual([{ box: "1a", base: 1000n, tax: 210n }]);
    expect(report.netTax).toBe(210n);

    await invoices
      .recordPayment({ invoiceId: invoice.id, payment: { amount: eur(500n) } })
      .orThrow();

    await s.service();

    const [payment] = await s.rows<{ id: string }>(
      "select id::text from better_supabase.ledger_transactions where tenant_id = $1 and metadata ->> 'invoiceId' = $2",
      [tenant, invoice.id],
    );

    await s.as(owner);

    expect(await booked("invoice_payment", payment!.id)).toEqual([
      { status: "posted", total: "500" },
    ]);

    const other = await invoices
      .create({
        organizationId: tenant,
        input: { title: "Mistake" },
        lines: [{ description: "Oops", unitAmount: eur(300n) }],
      })
      .orThrow();

    await invoices.issue({ invoiceId: other.id }).orThrow();
    await invoices.void({ invoiceId: other.id, reason: "mistake" }).orThrow();

    expect(await booked("invoice", other.id)).toEqual([
      { status: "reversed", total: "300" },
    ]);
    expect(await reversals("invoice")).toBe(1);
  });

  it("books a reversed payment under its own source, reversing the payment's entry", async () => {
    const transport = sqlTransport(s.sql);
    const invoices = createInvoices({ transport });

    const draft = await invoices
      .create({
        organizationId: tenant,
        input: { title: "Bounced" },
        lines: [{ description: "Work", unitAmount: eur(400n) }],
      })
      .orThrow();

    const invoice = await invoices.issue({ invoiceId: draft.id }).orThrow();

    await invoices
      .recordPayment({ invoiceId: invoice.id, payment: { amount: eur(400n) } })
      .orThrow();

    await s.service();

    const [payment] = await s.rows<{ id: string }>(
      "select id::text from better_supabase.ledger_transactions where tenant_id = $1 and metadata ->> 'invoiceId' = $2",
      [tenant, invoice.id],
    );

    await s.as(owner);
    await invoices
      .reversePayment({ paymentId: payment!.id, reason: "bounced" })
      .orThrow();
    await s.service();

    const [reversal] = await s.rows<{ id: string }>(
      "select id::text from better_supabase.ledger_transactions where tenant_id = $1 and reverses = $2",
      [tenant, payment!.id],
    );

    const links = await s.rows<{ linked: boolean; lines: string }>(
      `select r.reverses_id = e.id as linked,
         (select string_agg(ro.role || ':' || l.debit || '/' || l.credit, ',' order by l.position)
          from better_supabase.accounting_entry_lines l
          join better_supabase.accounting_account_roles ro on ro.account_id = l.account_id and ro.tenant_id = r.tenant_id
          where l.entry_id = r.id) as lines
       from better_supabase.accounting_entries r
       join better_supabase.accounting_entries e on e.tenant_id = r.tenant_id
         and e.source_type = 'invoice_payment' and e.source_id = $2
       where r.tenant_id = $1 and r.source_type = 'invoice_payment_reversal' and r.source_id = $3`,
      [tenant, payment!.id, reversal!.id],
    );

    const [balance] = await s.rows<{ debit: string; credit: string }>(
      `select sum(l.debit)::text as debit, sum(l.credit)::text as credit
       from better_supabase.accounting_entry_lines l
       join better_supabase.accounting_entries e on e.id = l.entry_id
       where e.tenant_id = $1 and e.status <> 'draft'`,
      [tenant],
    );

    await s.as(owner);

    expect(links).toEqual([
      { linked: true, lines: "bank:0/400,receivable:400/0" },
    ]);
    expect(await booked("invoice_payment", payment!.id)).toEqual([
      { status: "reversed", total: "400" },
    ]);
    expect(await booked("invoice_payment_reversal", reversal!.id)).toEqual([
      { status: "posted", total: "400" },
    ]);
    expect(balance?.debit).toBe(balance?.credit);
  });

  it("books party credit applied to an invoice from the receivable that holds it", async () => {
    const transport = sqlTransport(s.sql);
    const invoices = createInvoices({ transport });

    const { id: party } = await createContacts({ transport })
      .saveCompany({ organizationId: tenant, input: { name: "Prepaid" } })
      .orThrow();

    const draft = await invoices
      .create({
        organizationId: tenant,
        input: {
          title: "Prepaid work",
          company: { type: "company", id: party },
        },
        lines: [{ description: "Work", unitAmount: eur(800n) }],
      })
      .orThrow();

    const invoice = await invoices.issue({ invoiceId: draft.id }).orThrow();

    const payment = await invoices
      .recordPartyPayment({
        organizationId: tenant,
        payment: {
          partyId: party,
          amount: eur(1000n),
          allocations: [{ invoiceId: invoice.id, amount: eur(200n) }],
          reference: "prepaid-1",
        },
      })
      .orThrow();

    expect(
      await booked("invoice_party_payment", payment.creditTransactionId!),
    ).toEqual([{ status: "posted", total: "800" }]);

    await invoices
      .applyPartyCredit({
        partyId: party,
        invoiceId: invoice.id,
        amount: eur(300n),
      })
      .orThrow();

    await s.service();

    const [applied] = await s.rows<{ id: string }>(
      "select id::text from better_supabase.ledger_transactions where tenant_id = $1 and metadata ->> 'invoiceId' = $2 and metadata ->> 'method' = 'credit'",
      [tenant, invoice.id],
    );

    const lines = await s.rows<{
      role: string;
      debit: string;
      credit: string;
      party: string | null;
    }>(
      `select r.role, l.debit::text, l.credit::text, l.party_id::text as party
       from better_supabase.accounting_entries e
       join better_supabase.accounting_entry_lines l on l.entry_id = e.id
       join better_supabase.accounting_account_roles r on r.account_id = l.account_id and r.tenant_id = e.tenant_id
       where e.tenant_id = $1 and e.source_type = 'invoice_credit_application' and e.source_id = $2
       order by l.position`,
      [tenant, applied!.id],
    );

    await s.as(owner);

    expect(lines).toEqual([
      { role: "receivable", debit: "300", credit: "0", party },
      { role: "receivable", debit: "0", credit: "300", party },
    ]);
    expect(await booked("invoice_credit_application", applied!.id)).toEqual([
      { status: "posted", total: "300" },
    ]);
    expect(await booked("invoice_payment", applied!.id)).toEqual([]);

    await invoices.reversePayment({ paymentId: applied!.id }).orThrow();
    await s.service();

    const [undone] = await s.rows<{ id: string }>(
      "select id::text from better_supabase.ledger_transactions where tenant_id = $1 and reverses = $2",
      [tenant, applied!.id],
    );

    await s.as(owner);

    expect(await booked("invoice_credit_application", applied!.id)).toEqual([
      { status: "reversed", total: "300" },
    ]);
    expect(await booked("invoice_payment_reversal", undone!.id)).toEqual([
      { status: "posted", total: "300" },
    ]);
  });

  it("books an overpayment released to credit and its reversal", async () => {
    const transport = sqlTransport(s.sql);
    const invoices = createInvoices({ transport });

    const { id: party } = await createContacts({ transport })
      .saveCompany({ organizationId: tenant, input: { name: "Corrected" } })
      .orThrow();

    const draft = await invoices
      .create({
        organizationId: tenant,
        input: {
          title: "Billed wrong",
          company: { type: "company", id: party },
        },
        lines: [{ description: "Work", unitAmount: eur(500n) }],
      })
      .orThrow();

    const invoice = await invoices.issue({ invoiceId: draft.id }).orThrow();

    await invoices
      .recordPayment({
        invoiceId: invoice.id,
        payment: {
          amount: eur(500n),
          method: "bank",
          reference: "corrected-1",
        },
      })
      .orThrow();

    const note = await invoices.credit({ invoiceId: invoice.id }).orThrow();
    await invoices.issue({ invoiceId: note.id }).orThrow();

    const released = await invoices
      .releaseOverpayment({ invoiceId: invoice.id, reference: "correction" })
      .orThrow();

    const release = released.payments.find(
      (payment) => payment.method === "credit",
    )!;

    expect(await booked("invoice_credit_application", release.id)).toEqual([
      { status: "posted", total: "500" },
    ]);

    const undone = await invoices
      .reversePayment({ paymentId: release.id })
      .orThrow();

    expect(undone.balance).toEqual(eur(-500n));
    expect(await booked("invoice_credit_application", release.id)).toEqual([
      { status: "reversed", total: "500" },
    ]);
  });

  it("books an invoice charge, takes it back and writes the balance off", async () => {
    const transport = sqlTransport(s.sql);
    const invoices = createInvoices({ transport });

    const draft = await invoices
      .create({
        organizationId: tenant,
        input: { title: "Late payer" },
        lines: [{ description: "Work", unitAmount: eur(1000n) }],
      })
      .orThrow();

    const invoice = await invoices.issue({ invoiceId: draft.id }).orThrow();

    const charged = await invoices
      .charge({
        invoiceId: invoice.id,
        charge: { amount: eur(50n), description: "Late fee" },
      })
      .orThrow();

    const charge = charged.charges?.[0];

    expect(await booked("invoice_charge", charge!.id)).toEqual([
      { status: "posted", total: "50" },
    ]);

    const second = await invoices
      .charge({
        invoiceId: invoice.id,
        charge: { amount: eur(20n), description: "Reminder" },
      })
      .orThrow();

    const extra = second.charges?.find((each) => each.id !== charge!.id);

    await invoices.removeCharge({ chargeId: extra!.id }).orThrow();

    expect(await booked("invoice_charge", extra!.id)).toEqual([
      { status: "reversed", total: "20" },
    ]);

    await invoices
      .writeOff({ invoiceId: invoice.id, reason: "uncollectible" })
      .orThrow();

    expect(await booked("invoice_write_off", invoice.id)).toEqual([
      { status: "posted", total: "1050" },
    ]);
  });

  it("books an expense report on approval and its reimbursement", async () => {
    const expenses = createExpenses({ transport: sqlTransport(s.sql), tenant });

    const meals = await expenses
      .saveCategory({ key: "meals", name: "Meals" })
      .orThrow();

    await s.as(ada);

    const report = await expenses
      .create({ title: "Lunch", currency: "EUR" })
      .orThrow();

    await expenses
      .addLine({
        reportId: report.id,
        line: {
          categoryId: meals.id,
          spentOn: day("2026-10-01"),
          amount: eur(4000n),
          description: "Lunch",
        },
      })
      .orThrow();
    const submitted = await expenses.submit(report.id).orThrow();

    await s.as(owner);

    expect(await booked("expense_report", report.id)).toEqual([]);

    await s.value("better_supabase.decide_approval($1, 'approved')", [
      submitted.approvalId,
    ]);

    expect(await booked("expense_report", report.id)).toEqual([
      { status: "posted", total: "4000" },
    ]);

    await expenses
      .reimburse({ reportId: report.id, input: { reference: "SEPA-1" } })
      .orThrow();

    expect(await booked("expense_reimbursement", report.id)).toEqual([
      { status: "posted", total: "4000" },
    ]);
  });

  it("books stock value movements under average costing", async () => {
    const product = await s.value<{ id: string }>(
      "better_supabase.upsert_product($1, null, 'TEE', null, null, 'physical')",
      [tenant],
    );

    const variant = await s.value<{ id: string }>(
      "better_supabase.upsert_variant($1, null, 'TEE', '{}'::uuid[], null, null, null, true, false)",
      [product.id],
    );

    const location = await s.value<{ id: string }>(
      "better_supabase.upsert_location($1, null, 'WH', 'WH', 'warehouse')",
      [tenant],
    );

    await s.value(
      "better_supabase.set_stock_item($1, null, null, null, null, 'average', 'EUR')",
      [variant.id],
    );
    await s.value(
      `better_supabase.adjust_stock($1, $2, 10, 'receipt', null, '{"unitCost":"450","currency":"EUR"}'::jsonb)`,
      [variant.id, location.id],
    );
    await s.value("better_supabase.adjust_stock($1, $2, -2, 'damage', null)", [
      variant.id,
      location.id,
    ]);

    await s.service();

    const movements = await s.rows<{ status: string; total: string }>(
      `select e.status, (select sum(l.debit) from better_supabase.accounting_entry_lines l where l.entry_id = e.id)::text as total
       from better_supabase.accounting_entries e
       where e.tenant_id = $1 and e.source_type = 'stock_movement'
       order by e.number, e.id`,
      [tenant],
    );

    await s.as(owner);

    expect(movements).toEqual([
      { status: "posted", total: "4500" },
      { status: "posted", total: "900" },
    ]);
  });

  it("books lease rent and payments", async () => {
    const transport = sqlTransport(s.sql);
    const leases = createLeases({ transport, tenant });

    const company = await createContacts({ transport })
      .saveCompany({ organizationId: tenant, input: { name: "Acme" } })
      .orThrow();

    const unit = await s.value<{ id: string }>(
      "better_supabase.create_asset($1, 'unit', 'Flat 2A')",
      [tenant],
    );

    const lease = await leases
      .create({
        unitId: unit.id,
        party: { type: "company", id: company.id },
        startsOn: day("2026-01-01"),
        rent: eur(100_000n),
      })
      .orThrow();

    await leases.activate(lease.id).orThrow();
    await leases.postDueRent({ through: day("2026-02-15") }).orThrow();

    const charges = await leases.charges({ leaseId: lease.id }).orThrow();

    for (const charge of charges) {
      expect(await booked("lease_rent", charge.id)).toEqual([
        { status: "posted", total: "100000" },
      ]);
    }

    await leases
      .recordPayment({
        leaseId: lease.id,
        payment: { amount: eur(150_000n), reference: "bank-1" },
      })
      .orThrow();

    await s.service();

    const [payment] = await s.rows<{ total: string }>(
      `select (select sum(l.debit) from better_supabase.accounting_entry_lines l where l.entry_id = e.id)::text as total
       from better_supabase.accounting_entries e where e.tenant_id = $1 and e.source_type = 'lease_payment'`,
      [tenant],
    );

    await s.as(owner);

    expect(payment?.total).toBe("150000");
  });

  it("books a posted gift and reverses it on refund", async () => {
    const transport = sqlTransport(s.sql);
    const donations = createDonations({ transport, tenant });

    const company = await createContacts({ transport })
      .saveCompany({ organizationId: tenant, input: { name: "Donor" } })
      .orThrow();

    const gift = await donations
      .recordGift({
        donor: { type: "company", id: company.id },
        amount: eur(25_000n),
        receivedOn: day("2026-03-01"),
        method: "bank",
      })
      .orThrow();

    expect(await booked("gift", gift.id)).toEqual([
      { status: "posted", total: "25000" },
    ]);

    await s.service();
    await s.value("better_supabase.donation_settle($1, 'refunded')", [gift.id]);
    await s.as(owner);

    expect(await booked("gift", gift.id)).toEqual([
      { status: "reversed", total: "25000" },
    ]);
  });

  it("opens the next fiscal year for documents and reversals after year-end", async () => {
    const transport = sqlTransport(s.sql);
    const books = createAccounting({ transport });
    const invoices = createInvoices({ transport });
    const today = Temporal.Now.plainDateISO("UTC");
    const org = await s.organization(owner);

    await s.as(owner);
    await books
      .setup({ organizationId: org, input: { functionalCurrency: "EUR" } })
      .orThrow();
    await books
      .openFiscalYear({ organizationId: org, fiscalYear: today.year - 1 })
      .orThrow();

    const draft = await invoices
      .create({
        organizationId: org,
        input: { title: "New year" },
        lines: [{ description: "Work", unitAmount: eur(700n) }],
      })
      .orThrow();

    await invoices.issue({ invoiceId: draft.id }).orThrow();

    const years = await books.periods({ organizationId: org }).orThrow();

    expect(years).toHaveLength(24);
    expect(years.at(-1)?.endsOn.toString()).toBe(`${today.year}-12-31`);

    const later = `${today.year + 1}-01-01`;

    await s.service();
    await s.value(
      "better_supabase.accounting_reverse_source($1, 'invoice', $2, $3::date)",
      [org, draft.id, later],
    );

    const entries = await s.rows<{ status: string; date: string }>(
      `select e.status, e.entry_date::text as date from better_supabase.accounting_entries e
       where e.tenant_id = $1 order by e.entry_date`,
      [org],
    );

    await s.as(owner);

    expect(entries).toEqual([
      { status: "reversed", date: today.toString() },
      { status: "posted", date: later },
    ]);
  });

  it("books a document dated in a closed period in the next open one", async () => {
    const transport = sqlTransport(s.sql);
    const books = createAccounting({ transport });
    const invoices = createInvoices({ transport });
    const org = await s.organization(owner);

    await s.as(owner);
    await books
      .setup({ organizationId: org, input: { functionalCurrency: "EUR" } })
      .orThrow();

    const periods = await books
      .openFiscalYear({ organizationId: org, fiscalYear: 2026 })
      .orThrow();

    await books.closePeriod(periods[0]!.id).orThrow();

    const draft = await invoices
      .create({
        organizationId: org,
        input: { title: "Late" },
        lines: [{ description: "Work", unitAmount: eur(900n) }],
      })
      .orThrow();

    await invoices
      .issue({ invoiceId: draft.id, issuedOn: day("2026-01-20") })
      .orThrow();

    await s.service();

    const entries = await s.rows<{ status: string; date: string }>(
      `select e.status, e.entry_date::text as date from better_supabase.accounting_entries e
       where e.tenant_id = $1`,
      [org],
    );

    await s.as(owner);

    expect(entries).toEqual([{ status: "posted", date: "2026-02-01" }]);
  });
});
