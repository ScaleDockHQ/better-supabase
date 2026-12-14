/** Hand-written Exact Online answers, shaped after the REST API reference. */
export const ACCOUNT_ID = "11111111-1111-1111-1111-111111111111";
export const INVOICE_ID = "22222222-2222-2222-2222-222222222222";
export const GL_ID = "33333333-3333-3333-3333-333333333333";
export const GL_BANK = "44444444-4444-4444-4444-444444444444";

export const me: object = { d: { results: [{ CurrentDivision: 7 }] } };

export const accountCreated: object = {
  d: { ID: ACCOUNT_ID, Name: "Acme BV" },
};

export const invoiceCreated: object = {
  d: { InvoiceID: INVOICE_ID, InvoiceNumber: 20_260_001 },
};

export const entryCreated: object = {
  d: { EntryID: "55555555-5555-5555-5555-555555555555" },
};

export const noInvoice: object = { d: { results: [] } };

export const foundInvoice: object = {
  d: { results: [{ InvoiceID: INVOICE_ID }] },
};

export const receivablesPage = (next?: string): object => ({
  d: {
    results: [
      {
        InvoiceId: INVOICE_ID,
        Amount: 121,
        CurrencyCode: "EUR",
        InvoiceNumber: 20_260_001,
      },
      { Amount: 5 },
    ],
    ...(next === undefined ? {} : { __next: next }),
  },
});
