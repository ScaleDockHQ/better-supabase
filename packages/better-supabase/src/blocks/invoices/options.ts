import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.invoices.options`. */
export type InvoicesSqlOptions = {
  /**
   * The default title of a imported invoice, with `{number}` for its number,
   * such as `Offerte {number}`. A title in the import item or the call still
   * wins. Default `Invoice {number}`.
   */
  readonly titleTemplate?: string;
  /**
   * The default title of a imported opening balance, with `{number}` for its
   * number, such as `Offerte {number}`. A title in the import item or the call
   * still wins. Default `Opening balance {number}`.
   */
  readonly openingTitleTemplate?: string;
  readonly company?: string;
  readonly contact?: string;
  readonly prefix?: string;
  readonly creditPrefix?: string;
  readonly termsDays?: number;
  /**
   * `"percent"` when your own line table keeps discount and tax rates as
   * percentages, such as `vat_rate numeric(5, 2)`: the block converts them from
   * and to basis points. Default `"bps"`.
   */
  readonly lineRates?: "bps" | "percent";
  /**
   * How the discount column of your line table stores its rate, when it differs
   * from `lineRates`: `"bps"` for basis points next to percent tax rates.
   * Default: `lineRates`.
   */
  readonly lineDiscountRates?: "bps" | "percent";
  /**
   * App columns of the charges table, such as a `not null` kind, which
   * `charge()` sets from `fields`.
   */
  /**
   * `"app"` when the app keeps the totals columns itself, such as with VAT per
   * rate: the block never recounts or writes them and reads what they hold.
   */
  readonly totals?: "block" | "app";
  readonly providerPaymentMethods?: readonly string[];
  /**
   * `false` leaves out the unique `(invoice, position)` index on your own line
   * table, so the app can renumber lines in one update. Default `true`.
   */
  readonly linePositionKey?: boolean;
  readonly paymentsAfterWriteOff?: boolean;
  /**
   * `true` moves an invoice whose credit notes cover its total and charges to
   * the `credited` status, unpaid or paid (a refund follows), instead of
   * `paid`. It is a closed status: no `invoice.paid` event, no charges. Voiding
   * the credit note moves the invoice back to the status its balance gives. The
   * status column needs a `credited` value. Default `false`.
   */
  readonly creditedStatus?: boolean;
  /**
   * `true` also sends the `invoice.totals_corrected` event when
   * `recompute_invoice_totals` corrects an invoice. The correction is always
   * audited, and by default it sends no event. Default `false`.
   */
  readonly correctionEvents?: boolean;
  /**
   * The kind column's value that marks a deposit invoice, one of the values
   * `values.invoices.kind.invoice` maps to. `fromQuote` writes it on a deposit
   * invoice and finds the deposits to deduct by it and the quote link.
   */
  readonly depositKind?: string;
  readonly depositLine?: {
    readonly description?: string;
    readonly fields?: Readonly<Record<string, unknown>>;
  };
  /**
   * The one line the `open_item` import writes for the open balance.
   * `description` replaces `openingTitleTemplate` on the line (`{number}` is
   * the document number); `fields` sets columns your schema files add to the
   * line table, such as a required line type.
   */
  readonly openItemLine?: {
    readonly description?: string;
    readonly fields?: Readonly<Record<string, unknown>>;
  };
  readonly quoteLineValues?: Readonly<
    Record<string, Readonly<Record<string, string>>>
  >;
  /** The number prefix of a purchase bill. Default `BILL-`. */
  readonly purchasePrefix?: string;
  /** The number prefix of a purchase credit note. Default `BCN-`. */
  readonly purchaseCreditPrefix?: string;
  /**
   * The price difference a three-way match accepts per line: `bps` of the
   * expected amount or `amount` minor units, whichever is larger. Default `{
   * bps: 100, amount: 500 }`.
   */
  readonly matchTolerance?: { readonly bps?: number; readonly amount?: number };
  /**
   * The column of the app's invoice lines table that holds the catalog variant,
   * for a table that keeps product and variant apart. The three-way match then
   * compares it with the purchase order lines' variant. Default: the line's
   * product id.
   */
  readonly matchVariantColumn?: string;
  /**
   * Catalog variant lines without a `discountBps` or `unitAmount` take the
   * discount matrix's rule for the customer and quantity: its discount and its
   * fixed price (catalog `resolve_line_discount`). Needs the catalog block.
   * Default `false`, so lines price as before.
   */
  readonly discountMatrix?: boolean;
  /**
   * Adds a stored `search_tsv` column and a GIN index to invoices, so queries
   * match with `search_tsv @@ websearch_to_tsquery('simple', ...)`. Default
   * `false`.
   */
  readonly searchColumn?: boolean;
  /** Template rows skip events and cannot be issued. ADR 0244. */
  readonly templates?: boolean;
  /** A live invoice still needs a customer when template rows are on. */
  readonly requireParty?: boolean;
  /**
   * `true` keeps evidence of each reminder on the dunning history: recipient,
   * subject, provider message id, attachments, metadata (such as a workflow run
   * id) and who sent it. `record_invoice_reminder` records a reminder the app
   * sent itself, outside the dunning run, and can move the invoice to the level
   * it stands for. Over your own history table, map the columns you keep.
   * Default `false`.
   */
  readonly dunningEvidence?: boolean;
  /**
   * Sends draft purchase invoices through the `approvals` block before they can
   * be issued. Needs the `approvals` block and `columns.invoices.direction`.
   * Default `false`.
   */
  readonly standaloneApprovals?: boolean;
  /**
   * `"schema.function"`: an app function `(tenant, invoice_id uuid) returns
   * boolean` whose `false` skips the block's default approval step for a
   * purchase invoice. Matching tenant approval policies still apply. Needs
   * `standaloneApprovals`.
   */
  readonly approvalRequired?: string;
  /**
   * Default approval policy for purchase invoices when `standaloneApprovals` is
   * on. Defaults to one step for holders of `invoices.approve`.
   */
  readonly policy?: Readonly<Record<string, unknown>>;
  /**
   * `true` evaluates only matching tenant approval policies on
   * `submit_purchase_invoice` and never contributes the block's default step:
   * when no tenant policy matches, the bill issues immediately as
   * `not_required`. Needs `standaloneApprovals`. Default `false`.
   */
  readonly tenantPolicyOnly?: boolean;
};

export const invoicesSqlOptions: BlockOptionsSchema<InvoicesSqlOptions> =
  blockOptions<InvoicesSqlOptions>({
    titleTemplate: option.string({ default: "Invoice {number}" }),
    openingTitleTemplate: option.string({
      default: "Opening balance {number}",
    }),
    company: option.string({ default: "company" }),
    contact: option.string({ default: "person" }),
    prefix: option.string({ default: "INV-" }),
    creditPrefix: option.string({ default: "CN-" }),
    termsDays: option.number({ default: 30 }),
    lineRates: option.string<"bps" | "percent">({ default: "bps" }),
    lineDiscountRates: option.string<"bps" | "percent">(),
    totals: option.string<"block" | "app">({ default: "block" }),
    providerPaymentMethods: option.strings({ default: ["stripe", "order"] }),
    linePositionKey: option.boolean({ default: true }),
    paymentsAfterWriteOff: option.boolean({ default: false }),
    creditedStatus: option.boolean({ default: false }),
    correctionEvents: option.boolean({ default: false }),
    depositKind: option.string(),
    depositLine:
      option.unknown<NonNullable<InvoicesSqlOptions["depositLine"]>>(),
    openItemLine:
      option.unknown<NonNullable<InvoicesSqlOptions["openItemLine"]>>(),
    quoteLineValues:
      option.unknown<NonNullable<InvoicesSqlOptions["quoteLineValues"]>>(),
    purchasePrefix: option.string({ default: "BILL-" }),
    purchaseCreditPrefix: option.string({ default: "BCN-" }),
    matchTolerance:
      option.unknown<NonNullable<InvoicesSqlOptions["matchTolerance"]>>(),
    matchVariantColumn: option.string(),
    discountMatrix: option.boolean({ default: false }),
    searchColumn: option.boolean({ default: false }),
    templates: option.boolean({ default: false }),
    dunningEvidence: option.boolean({ default: false }),
    requireParty: option.boolean({ default: false }),
    standaloneApprovals: option.boolean({ default: false }),
    approvalRequired: option.string(),
    policy: option.unknown<NonNullable<InvoicesSqlOptions["policy"]>>(),
    tenantPolicyOnly: option.boolean({ default: false }),
  });
