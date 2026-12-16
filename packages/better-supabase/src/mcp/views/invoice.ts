import type { InvoiceStatus } from "../../blocks/invoices/invoices.ts";
import type { UiView } from "../ui.ts";
import type { BlockViewOptions } from "./document.ts";

import { ISO_4217_MINOR_UNITS } from "../../commerce/iso4217.ts";
import { blockView, viewDocument } from "./document.ts";

/** The texts of `invoiceView`. */
export interface InvoiceViewLabels {
  readonly invoice: string;
  readonly creditNote: string;
  readonly draft: string;
  readonly status: string;
  /** Status names by value. A missing one is shown as `partially paid`. */
  readonly statuses: Readonly<Partial<Record<InvoiceStatus, string>>>;
  readonly overdue: string;
  readonly issuedOn: string;
  readonly dueOn: string;
  readonly description: string;
  readonly quantity: string;
  readonly unitAmount: string;
  readonly subtotal: string;
  readonly tax: string;
  readonly total: string;
  readonly paid: string;
  readonly balance: string;
  readonly incomplete: string;
  readonly cancelled: string;
}

const LABELS: InvoiceViewLabels = {
  invoice: "Invoice",
  creditNote: "Credit note",
  draft: "Draft",
  status: "Status",
  statuses: {},
  overdue: "Overdue",
  issuedOn: "Issued",
  dueOn: "Due",
  description: "Description",
  quantity: "Quantity",
  unitAmount: "Unit price",
  subtotal: "Subtotal",
  tax: "Tax",
  total: "Total",
  paid: "Paid",
  balance: "Balance",
  incomplete: "Some details were left out because the invoice is too large.",
  cancelled: "The invoice was not loaded.",
};

/** The currencies whose minor units are not hundredths. */
const DIGITS = Object.fromEntries(
  Object.entries(ISO_4217_MINOR_UNITS).filter(([, digits]) => digits !== 2),
);

const CSS = `
dl { display: flex; flex-wrap: wrap; gap: 0.5rem 1.5rem; margin: 0.75rem 0; }
dt { font-size: 0.875rem; color: var(--color-text-secondary, light-dark(#525252, #a3a3a3)); }
dd { margin: 0; }
.scroll { overflow-x: auto; }
table { width: 100%; border-collapse: collapse; }
th, td { padding: 0.5rem; text-align: start; border-bottom: 1px solid var(--color-border-primary, light-dark(#d4d4d4, #404040)); }
th.number, td.number { text-align: end; font-variant-numeric: tabular-nums; }
tfoot td, tfoot th { border-bottom: 0; }
tr.strong { font-weight: 600; }
`;

/**
 * Money is a string of minor units. It goes to `Intl.NumberFormat` as a decimal
 * string, so a large amount keeps every digit.
 */
const SCRIPT = `
const { labels, digits } = config;

const money = (value) => {
  if (value === null || typeof value !== "object" || !/^-?\\d+$/.test(String(value.amount))) return "";
  const scale = digits[value.currency] ?? 2;
  const text = String(value.amount);
  const negative = text.startsWith("-");
  const units = text.slice(negative ? 1 : 0).padStart(scale + 1, "0");
  const whole = units.slice(0, units.length - scale);
  const decimal = (negative ? "-" : "") + whole + (scale === 0 ? "" : "." + units.slice(-scale));

  try {
    return new Intl.NumberFormat(host.locale, {
      style: "currency",
      currency: value.currency,
      minimumFractionDigits: scale,
      maximumFractionDigits: scale,
    }).format(decimal);
  } catch {
    return decimal + " " + String(value.currency);
  }
};

const day = (value) => {
  if (typeof value !== "string") return undefined;
  const date = new Date(value + "T00:00:00Z");
  return Number.isNaN(date.getTime())
    ? value
    : new Intl.DateTimeFormat(host.locale, { dateStyle: "medium", timeZone: "UTC" }).format(date);
};

const fact = (label, value) => value === undefined || value === "" ? [] : [el("div", {}, el("dt", {}, label), el("dd", {}, value))];

const row = (label, value, strong) => value === undefined ? [] : [
  el("tr", { class: strong ? "strong" : undefined }, el("th", { scope: "row", colspan: 2, class: "number" }, label), el("td", { class: "number" }, money(value))),
];

const showInvoice = (result) => {
  const invoice = result.structuredContent;

  if (result.isError || invoice === undefined) {
    root.replaceChildren(el("p", { class: "notice" }, textOf(result)));
    return;
  }

  const kind = invoice.kind === "credit_note" ? labels.creditNote : labels.invoice;
  const totals = invoice.totals ?? {};
  const status = labels.statuses[invoice.status] ?? String(invoice.status ?? "").replaceAll("_", " ");

  root.replaceChildren(
    el("h1", {}, kind, " ", invoice.identifier ?? labels.draft),
    el("p", { class: "muted" }, invoice.title),
    ...(isCut(result) ? [el("p", { class: "notice" }, labels.incomplete)] : []),
    el("dl", {},
      fact(labels.status, invoice.overdue ? status + ", " + labels.overdue.toLowerCase() : status),
      fact(labels.issuedOn, day(invoice.issuedOn)),
      fact(labels.dueOn, day(invoice.dueOn)),
    ),
    el("div", { class: "scroll" }, el("table", {},
      el("thead", {}, el("tr", {},
        el("th", { scope: "col" }, labels.description),
        el("th", { scope: "col", class: "number" }, labels.quantity),
        el("th", { scope: "col", class: "number" }, labels.unitAmount),
      )),
      el("tbody", {}, (invoice.lines ?? []).map((line) => el("tr", {},
        el("td", {}, line.description),
        el("td", { class: "number" }, line.quantity, line.unit === undefined ? "" : " " + line.unit),
        el("td", { class: "number" }, money(line.unitAmount)),
      ))),
      el("tfoot", {},
        row(labels.subtotal, totals.subtotal),
        row(labels.tax, totals.taxTotal),
        row(labels.total, totals.total, true),
        row(labels.paid, invoice.paidTotal),
        row(labels.balance, invoice.balance, true),
      ),
    )),
  );
};

host.onresult = showInvoice;
host.oncancel = () => root.replaceChildren(el("p", { class: "notice" }, labels.cancelled));
`;

/**
 * A read-only view of one invoice of the `invoices` block. The tool returns the
 * invoice as `bsb.invoices.get()` does, and the view shows its number, dates,
 * lines and totals in the host's locale.
 */
export function invoiceView(
  options: BlockViewOptions<InvoiceViewLabels> = {},
): UiView {
  const labels = { ...LABELS, ...options.labels };

  return blockView({
    name: options.name ?? "invoice",
    description: "An invoice with its lines and totals.",
    html: viewDocument({
      title: labels.invoice,
      ...(options.lang === undefined ? {} : { lang: options.lang }),
      css: CSS,
      config: { labels, digits: DIGITS },
      script: SCRIPT,
    }),
  });
}
