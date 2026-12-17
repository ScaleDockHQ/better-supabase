import type {
  SyncConnectionInfo,
  SyncPushRequest,
} from "better-supabase/blocks/sync";

import { SyncProviderError } from "better-supabase/blocks/sync";
import { describe, expect, it } from "vitest";

import type { VismaSyncOptions } from "../src/index.ts";

import { VISMA_SANDBOX_API_URL, vismaEAccountingSync } from "../src/index.ts";
import * as fx from "./fixtures/responses.ts";

interface Call {
  readonly method: string;
  readonly url: string;
  readonly headers: Headers;
  readonly body: unknown;
}

interface Answer {
  readonly status?: number;
  readonly body?: unknown;
  readonly headers?: Record<string, string>;
}

function fakeFetch(answers: readonly Answer[]) {
  const calls: Call[] = [];
  let index = 0;

  const fetch: typeof globalThis.fetch = (input, init) => {
    const answer = answers[index] ?? { status: 500 };

    index += 1;
    calls.push({
      method: init?.method ?? "GET",
      url: String(input),
      headers: new Headers(init?.headers),
      body: typeof init?.body === "string" ? JSON.parse(init.body) : undefined,
    });

    return Promise.resolve(
      new Response(
        answer.body === undefined ? null : JSON.stringify(answer.body),
        {
          status: answer.status ?? 200,
          ...(answer.headers === undefined ? {} : { headers: answer.headers }),
        },
      ),
    );
  };

  return { fetch, calls };
}

const connection: SyncConnectionInfo = {
  id: "c",
  organizationId: "o",
  provider: "visma-eaccounting",
  credentialRef: null,
  scopes: [],
  settings: {
    termsOfPaymentId: fx.TERMS_ID,
    vatRates: { "21": fx.VAT_21 },
    ledgerAccounts: { "8000": "3001", "1100": 1930 },
  },
  conflictPolicy: {},
  termsAcceptedAt: undefined,
};

const request = (
  entity: string,
  payload: unknown,
  extra: Partial<SyncPushRequest> = {},
): SyncPushRequest => ({
  connection,
  entity,
  localId: "L-1",
  remoteId: undefined,
  remoteVersion: undefined,
  payload,
  idempotencyKey: "k",
  attempt: 1,
  force: false,
  ...extra,
});

const invoice = {
  number: "2026-001",
  contactRemoteId: fx.CUSTOMER_ID,
  issueDate: "2026-12-01",
  dueDate: "2026-12-31",
  currency: "EUR",
  lines: [
    {
      description: "Work",
      quantity: "2",
      unitPrice: "50.00",
      taxRate: "21",
      ledgerAccount: "8000",
    },
  ],
};

const posting = {
  date: "2026-12-01",
  description: "Bank fee",
  currency: "EUR",
  lines: [
    { account: "8000", debit: "10.00" },
    { account: "1100", credit: "10.00" },
  ],
};

const failure = async (run: Promise<unknown>): Promise<SyncProviderError> => {
  const error = await run.then(
    () => undefined,
    (cause: unknown) => cause,
  );

  expect(error).toBeInstanceOf(SyncProviderError);

  // SAFETY: the assertion above checked the class.
  return error as SyncProviderError;
};

const setup = (
  answers: readonly Answer[],
  extra: Partial<VismaSyncOptions> = {},
) => {
  const { fetch, calls } = fakeFetch(answers);
  const tokens: string[] = [];

  return {
    calls,
    tokens,
    provider: vismaEAccountingSync({
      accessToken:
        () =>
        ({ refresh }) => {
          const token = refresh ? "fresh" : "stale";

          tokens.push(token);

          return token;
        },
      fetch,
      now: () => 1_000_000,
      ...extra,
    }),
  };
};

describe("vismaEAccountingSync customers", () => {
  it("creates a customer when no customer has the number", async () => {
    const { provider, calls } = setup([
      { body: fx.empty },
      { status: 201, body: fx.customerCreated },
    ]);

    const result = await provider.push(
      request("contact", {
        name: "Acme BV",
        reference: "C-1",
        email: "billing@acme.test",
        vatNumber: "NL123456789B01",
        address: {
          street: "Main 1",
          postalCode: "3511 AA",
          city: "Utrecht",
          country: "NL",
        },
      }),
    );

    expect(result).toEqual({ remoteId: fx.CUSTOMER_ID });
    expect(calls[0]?.url).toBe(
      "https://eaccountingapi.vismaonline.com/v2/customers?%24filter=CustomerNumber+eq+%27C-1%27&%24pagesize=1",
    );
    expect(calls[1]?.method).toBe("POST");
    expect(calls[1]?.url).toBe(
      "https://eaccountingapi.vismaonline.com/v2/customers",
    );
    expect(calls[1]?.body).toEqual({
      Name: "Acme BV",
      IsPrivatePerson: false,
      IsActive: true,
      TermsOfPaymentId: fx.TERMS_ID,
      CustomerNumber: "C-1",
      EmailAddress: "billing@acme.test",
      VatNumber: "NL123456789B01",
      InvoiceAddress1: "Main 1",
      InvoicePostalCode: "3511 AA",
      InvoiceCity: "Utrecht",
      InvoiceCountryCode: "NL",
    });
    expect(calls[1]?.headers.get("authorization")).toBe("Bearer stale");
  });

  it("updates the customer a retried create finds by number", async () => {
    const { provider, calls } = setup([
      { body: fx.customerFound },
      { body: fx.customerCreated },
    ]);

    const result = await provider.push(
      request("contact", { name: "Acme BV", reference: "C-1" }),
    );

    expect(result).toEqual({ remoteId: fx.CUSTOMER_ID });
    expect(calls[1]?.method).toBe("PUT");
    expect(calls[1]?.url).toContain(`/customers/${fx.CUSTOMER_ID}`);
  });

  it("updates a known customer without a lookup", async () => {
    const { provider, calls } = setup([{ body: fx.customerCreated }]);

    await provider.push(
      request("contact", { name: "A" }, { remoteId: fx.CUSTOMER_ID }),
    );

    expect(calls).toHaveLength(1);
    expect(calls[0]?.method).toBe("PUT");
  });

  it("refuses a remote id that is not a GUID", async () => {
    const { provider, calls } = setup([]);

    const error = await failure(
      provider.push(request("contact", { name: "A" }, { remoteId: "../x" })),
    );

    expect(error.code).toBe("VISMA_ID_INVALID");
    expect(calls).toHaveLength(0);
  });

  it("needs the terms of payment setting", async () => {
    const { provider } = setup([]);

    const error = await failure(
      provider.push(
        request(
          "contact",
          { name: "A" },
          { connection: { ...connection, settings: {} } },
        ),
      ),
    );

    expect(error.kind).toBe("permanent");
    expect(error.code).toBe("VISMA_TERMS_MISSING");
  });

  it("uses the sandbox host when asked", async () => {
    const { provider, calls } = setup([{ body: fx.customerCreated }], {
      baseUrl: VISMA_SANDBOX_API_URL,
    });

    await provider.push(request("contact", { name: "A" }));

    expect(calls[0]?.url).toBe(`${VISMA_SANDBOX_API_URL}/customers`);
  });
});

describe("vismaEAccountingSync invoices", () => {
  it("creates a draft with mapped VAT rates and accounts", async () => {
    const { provider, calls } = setup([
      { body: fx.empty },
      { status: 201, body: fx.draftCreated },
    ]);

    const result = await provider.push(request("invoice", invoice));

    expect(result).toEqual({ remoteId: fx.DRAFT_ID });
    expect(calls[0]?.url).toContain("/customerinvoicedrafts?");
    expect(calls[0]?.url).toContain("YourReference+eq+%272026-001%27");
    expect(calls[1]?.body).toEqual({
      CustomerId: fx.CUSTOMER_ID,
      InvoiceDate: "2026-12-01",
      DueDate: "2026-12-31",
      CurrencyCode: "EUR",
      YourReference: "2026-001",
      OurReference: "2026-001",
      RotReducedInvoicingType: 0,
      EuThirdParty: false,
      Rows: [
        {
          LineNumber: 1,
          IsTextRow: false,
          Text: "Work",
          Quantity: 2,
          UnitPrice: 50,
          VatRateId: fx.VAT_21,
          AccountNumber: 3001,
        },
      ],
    });
  });

  it("returns the draft a retried create finds", async () => {
    const { provider, calls } = setup([{ body: fx.draftFound }]);

    const result = await provider.push(request("invoice", invoice));

    expect(result).toEqual({ remoteId: fx.DRAFT_ID });
    expect(calls).toHaveLength(1);
  });

  it("updates a known draft in place", async () => {
    const { provider, calls } = setup([{ body: fx.draftCreated }]);

    await provider.push(request("invoice", invoice, { remoteId: fx.DRAFT_ID }));

    expect(calls[0]?.method).toBe("PUT");
    expect(calls[0]?.url).toContain(`/customerinvoicedrafts/${fx.DRAFT_ID}`);
  });

  it("books the draft into an invoice with invoices: invoice", async () => {
    const { provider, calls } = setup(
      [
        { body: fx.empty },
        { body: fx.empty },
        { status: 201, body: fx.draftCreated },
        { body: fx.invoiceBooked },
      ],
      { invoices: "invoice" },
    );

    const result = await provider.push(request("invoice", invoice));

    expect(result).toEqual({ remoteId: fx.INVOICE_ID });
    expect(calls[0]?.url).toContain("/customerinvoices?");
    expect(calls[3]?.method).toBe("POST");
    expect(calls[3]?.url).toContain(
      `/customerinvoicedrafts/${fx.DRAFT_ID}/convert`,
    );
  });

  it("returns a booked invoice a retried create finds", async () => {
    const { provider, calls } = setup([{ body: fx.invoiceFound }], {
      invoices: "invoice",
    });

    const result = await provider.push(request("invoice", invoice));

    expect(result).toEqual({ remoteId: fx.INVOICE_ID });
    expect(calls).toHaveLength(1);
  });

  it("converts a draft that a failed run left behind", async () => {
    const { provider, calls } = setup(
      [{ body: fx.empty }, { body: fx.draftFound }, { body: fx.invoiceBooked }],
      { invoices: "invoice" },
    );

    const result = await provider.push(request("invoice", invoice));

    expect(result).toEqual({ remoteId: fx.INVOICE_ID });
    expect(calls[2]?.url).toContain("/convert");
  });

  it("leaves a booked invoice as it is", async () => {
    const { provider, calls } = setup([], { invoices: "invoice" });

    const result = await provider.push(
      request("invoice", invoice, { remoteId: fx.INVOICE_ID }),
    );

    expect(result).toEqual({ remoteId: fx.INVOICE_ID });
    expect(calls).toHaveLength(0);
  });

  it("fails an unmapped tax rate as permanent", async () => {
    const { provider } = setup([]);

    const error = await failure(
      provider.push(
        request("invoice", {
          ...invoice,
          lines: [{ ...invoice.lines[0], taxRate: "9" }],
        }),
      ),
    );

    expect(error.code).toBe("VISMA_VAT_UNMAPPED");
  });

  it("fails an unmapped ledger account as permanent", async () => {
    const { provider } = setup([]);

    const error = await failure(
      provider.push(
        request("invoice", {
          ...invoice,
          lines: [{ ...invoice.lines[0], ledgerAccount: "9999" }],
        }),
      ),
    );

    expect(error.code).toBe("VISMA_LEDGER_UNMAPPED");
  });
});

describe("vismaEAccountingSync vouchers", () => {
  it("creates a voucher with debit and credit rows", async () => {
    const { provider, calls } = setup([
      { status: 201, body: fx.voucherCreated },
    ]);

    const result = await provider.push(request("posting", posting));

    expect(result).toEqual({ remoteId: fx.VOUCHER_ID });
    expect(calls[0]?.url).toBe(
      "https://eaccountingapi.vismaonline.com/v2/vouchers",
    );
    expect(calls[0]?.body).toEqual({
      VoucherDate: "2026-12-01",
      VoucherText: "Bank fee",
      VoucherType: 2,
      Rows: [
        {
          AccountNumber: 3001,
          DebitAmount: 10,
          CreditAmount: 0,
          TransactionText: "Bank fee",
        },
        {
          AccountNumber: 1930,
          DebitAmount: 0,
          CreditAmount: 10,
          TransactionText: "Bank fee",
        },
      ],
    });
  });

  it("does not write a voucher that synced before", async () => {
    const { provider, calls } = setup([]);

    await provider.push(
      request("posting", posting, { remoteId: fx.VOUCHER_ID }),
    );

    expect(calls).toHaveLength(0);
  });

  it("refuses an account number that is not digits", async () => {
    const { provider } = setup([]);

    const error = await failure(
      provider.push(
        request("posting", posting, {
          connection: {
            ...connection,
            settings: { ledgerAccounts: { "8000": "abc", "1100": "1930" } },
          },
        }),
      ),
    );

    expect(error.code).toBe("VISMA_ACCOUNT_INVALID");
  });
});

describe("vismaEAccountingSync errors", () => {
  it("refreshes the token once after a 401 and retries", async () => {
    const { provider, calls, tokens } = setup([
      { status: 401 },
      { body: fx.customerCreated },
    ]);

    await provider.push(request("contact", { name: "A" }));

    expect(tokens).toEqual(["stale", "fresh"]);
    expect(calls[1]?.headers.get("authorization")).toBe("Bearer fresh");
  });

  it("fails as unauthorized after a second 401", async () => {
    const { provider } = setup([{ status: 401 }, { status: 401 }]);

    const error = await failure(
      provider.push(request("contact", { name: "A" })),
    );

    expect(error.kind).toBe("unauthorized");
  });

  it("holds back the connection for Retry-After on a 429", async () => {
    const { provider } = setup([
      { status: 429, headers: { "retry-after": "30" } },
    ]);

    const error = await failure(
      provider.push(request("contact", { name: "A" })),
    );

    expect(error.kind).toBe("rate_limited");
    expect(error.retryAfterSeconds).toBe(30);
    expect(error.scope).toBe("connection");
  });

  it("reports validation errors as permanent with their fields", async () => {
    const { provider } = setup([{ status: 400, body: fx.validationError }]);

    const error = await failure(
      provider.push(request("contact", { name: "A" })),
    );

    expect(error.kind).toBe("permanent");
    expect(error.code).toBe("VISMA_4000");
    expect(error.message).toBe(
      "Validation failed (InvoicePostalCode: is required)",
    );
  });

  it("retries a server error as transient", async () => {
    const { provider } = setup([{ status: 503 }]);

    const error = await failure(
      provider.push(request("contact", { name: "A" })),
    );

    expect(error.kind).toBe("transient");
  });

  it("retries a network failure as transient", async () => {
    const provider = vismaEAccountingSync({
      accessToken: () => () => "t",
      fetch: () => Promise.reject(new TypeError("offline")),
    });

    const error = await failure(
      provider.push(request("contact", { name: "A" })),
    );

    expect(error.kind).toBe("transient");
    expect(error.code).toBe("network");
  });
});

describe("vismaEAccountingSync payments", () => {
  it("reports payment status page by page", async () => {
    const { provider, calls } = setup([
      { body: fx.invoicesPage(1, 2) },
      { body: fx.invoicesPage(2, 2) },
    ]);

    const first = await provider.pull?.({
      connection,
      stream: "payments",
      cursor: null,
    });

    expect(calls[0]?.url).toContain(
      "/customerinvoices?%24page=1&%24pagesize=100",
    );
    expect(first?.done).toBe(false);
    expect(first?.cursor).toEqual({ page: 2 });
    expect(first?.items).toEqual([
      {
        entity: "payment_status",
        remoteId: fx.INVOICE_ID,
        data: {
          invoiceRemoteId: fx.INVOICE_ID,
          state: "partially_paid",
          paid: "100.00",
          outstanding: "21.00",
          currency: "EUR",
        },
      },
      {
        entity: "payment_status",
        remoteId: "77777777-7777-7777-7777-777777777777",
        data: {
          invoiceRemoteId: "77777777-7777-7777-7777-777777777777",
          state: "paid",
          paid: "50.00",
          outstanding: "0.00",
          currency: "EUR",
        },
      },
    ]);

    const second = await provider.pull?.({
      connection,
      stream: "payments",
      cursor: first?.cursor,
    });

    expect(calls[1]?.url).toContain("%24page=2");
    expect(second?.done).toBe(true);
    expect(second?.cursor).toEqual({ page: 1 });
  });

  it("refuses an unknown stream", async () => {
    const { provider } = setup([]);

    const error = await failure(
      provider.pull?.({ connection, stream: "orders", cursor: null }) ??
        Promise.resolve(),
    );

    expect(error.code).toBe("VISMA_STREAM_UNKNOWN");
  });
});
