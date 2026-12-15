/** Hand-written Moneybird answers, shaped after the public API reference. */
export const contactCreated = {
  id: "100",
  version: 1_700_000_001,
  company_name: "Acme BV",
};

export const invoiceCreated = {
  id: "200",
  version: 1_700_000_002,
  state: "draft",
  invoice_id: null,
  total_paid: "0.0",
};

export const journalCreated = { id: "300", version: 1_700_000_003 };

export const salesInvoices = [
  {
    id: "200",
    state: "paid",
    total_paid: "121.0",
    currency: "EUR",
    paid_at: "2026-12-05",
  },
  {
    id: "201",
    state: "open",
    total_paid: "20.0",
    currency: "EUR",
    paid_at: null,
  },
  {
    id: "202",
    state: "late",
    total_paid: "0.0",
    currency: "EUR",
    paid_at: null,
  },
  {
    id: "203",
    state: "uncollectible",
    total_paid: "0.0",
    currency: "EUR",
    paid_at: null,
  },
] as const;

export const ledgerAccounts = [
  { id: "9001", name: "Omzet", account_type: "revenue", account_id: "8000" },
  { id: "9002", name: "Huur", account_type: "expenses" },
  { name: "no id" },
] as const;
