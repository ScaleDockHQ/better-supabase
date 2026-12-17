/**
 * Hand-written Visma eAccounting answers, shaped after the API v2 reference
 * (https://eaccountingapi.vismaonline.com/swagger/ui/index). None of them came
 * from a live company.
 */
export const CUSTOMER_ID = "11111111-1111-1111-1111-111111111111";
export const DRAFT_ID = "22222222-2222-2222-2222-222222222222";
export const INVOICE_ID = "33333333-3333-3333-3333-333333333333";
export const VOUCHER_ID = "44444444-4444-4444-4444-444444444444";
export const TERMS_ID = "55555555-5555-5555-5555-555555555555";
export const VAT_21 = "66666666-6666-6666-6666-666666666666";

const list = (rows: readonly object[], page = 1, pages = 1): object => ({
  Meta: {
    CurrentPage: page,
    PageSize: 100,
    TotalNumberOfPages: pages,
    TotalNumberOfResults: rows.length,
    ServerTimeUtc: "2026-12-16T10:00:00Z",
  },
  Data: rows,
});

export const empty: object = list([]);

export const customerCreated: object = {
  Id: CUSTOMER_ID,
  CustomerNumber: "C-1",
  Name: "Acme BV",
};

export const customerFound: object = list([{ Id: CUSTOMER_ID }]);

export const draftCreated: object = { Id: DRAFT_ID, CustomerId: CUSTOMER_ID };

export const draftFound: object = list([{ Id: DRAFT_ID }]);

export const invoiceBooked: object = { Id: INVOICE_ID, InvoiceNumber: 1001 };

export const invoiceFound: object = list([{ Id: INVOICE_ID }]);

export const voucherCreated: object = {
  Id: VOUCHER_ID,
  NumberAndNumberSeries: "A1",
};

export const invoicesPage = (page: number, pages: number): object =>
  list(
    [
      {
        Id: INVOICE_ID,
        TotalAmountInvoiceCurrency: 121,
        RemainingAmountInvoiceCurrency: 21,
        CurrencyCode: "EUR",
      },
      {
        Id: "77777777-7777-7777-7777-777777777777",
        TotalAmountInvoiceCurrency: 50,
        RemainingAmountInvoiceCurrency: 0,
        CurrencyCode: "EUR",
      },
      { TotalAmount: 5 },
    ],
    page,
    pages,
  );

export const validationError: object = {
  ErrorCode: 4000,
  DeveloperErrorMessage: "Validation failed",
  ErrorId: "abc",
  ValidationErrors: [
    { PropertyName: "InvoicePostalCode", ErrorMessage: "is required" },
  ],
};

export const tokens: object = {
  access_token: "at-2",
  refresh_token: "rt-2",
  expires_in: 3600,
  token_type: "Bearer",
  scope: "ea:api ea:sales offline_access",
};
