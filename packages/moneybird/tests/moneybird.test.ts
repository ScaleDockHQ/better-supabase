import type {
  SyncConnectionInfo,
  SyncPushRequest,
} from "better-supabase/blocks/sync";

import { SyncProviderError } from "better-supabase/blocks/sync";
import { describe, expect, it } from "vitest";

import { listMoneybirdLedgerAccounts, moneybirdSync } from "../src/index.ts";
import * as fixtures from "./fixtures/responses.ts";

interface Call {
  readonly method: string;
  readonly url: string;
  readonly headers: Headers;
  readonly body: unknown;
}

type Answer = {
  status?: number;
  body?: unknown;
  headers?: Record<string, string>;
};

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
        answer.body === undefined ? "" : JSON.stringify(answer.body),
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
  provider: "moneybird",
  credentialRef: null,
  scopes: [],
  settings: {
    administrationId: "42",
    taxRates: { "21": "tax-21" },
    ledgerAccounts: { "8000": "9001", "1100": "9002" },
    paymentConditionId: "pc-1",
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
  contactRemoteId: "100",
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

const failure = async (run: Promise<unknown>): Promise<SyncProviderError> => {
  const error = await run.then(
    () => undefined,
    (cause: unknown) => cause,
  );

  expect(error).toBeInstanceOf(SyncProviderError);

  return error as SyncProviderError;
};

const provider = (answers: readonly Answer[], send?: "Manual" | "Email") => {
  const { fetch, calls } = fakeFetch(answers);

  return {
    calls,
    provider: moneybirdSync({
      token: () => "tok",
      fetch,
      ...(send === undefined ? {} : { send }),
    }),
  };
};

describe("moneybirdSync contacts", () => {
  it("creates a contact after a customer id lookup misses", async () => {
    const { provider: sync, calls } = provider([
      { status: 404, body: { error: "not found" } },
      { status: 201, body: fixtures.contactCreated },
    ]);

    const result = await sync.push(
      request("contact", {
        name: "Acme BV",
        reference: "C-9",
        vatNumber: "NL1",
        address: { postalCode: "3511AA", city: "Utrecht" },
      }),
    );

    expect(result).toEqual({ remoteId: "100", remoteVersion: "1700000001" });
    expect(calls[0]?.url).toBe(
      "https://moneybird.com/api/v2/42/contacts/customer_id/C-9.json",
    );
    expect(calls[0]?.headers.get("authorization")).toBe("Bearer tok");
    expect(calls[1]?.method).toBe("POST");
    expect(calls[1]?.body).toEqual({
      contact: {
        company_name: "Acme BV",
        customer_id: "C-9",
        tax_number: "NL1",
        zipcode: "3511AA",
        city: "Utrecht",
      },
    });
  });

  it("updates the remote contact when the id map has one", async () => {
    const { provider: sync, calls } = provider([
      { body: fixtures.contactCreated },
    ]);

    await sync.push(request("contact", { name: "Acme" }, { remoteId: "100" }));

    expect(calls).toHaveLength(1);
    expect(calls[0]?.method).toBe("PATCH");
    expect(calls[0]?.url).toContain("/contacts/100.json");
  });

  it("refuses a remote id that could escape the path", async () => {
    const { provider: sync } = provider([]);

    const error = await failure(
      sync.push(request("contact", { name: "A" }, { remoteId: "../x" })),
    );

    expect(error.code).toBe("MONEYBIRD_ID_INVALID");
  });
});

describe("moneybirdSync invoices", () => {
  it("creates a draft with mapped tax rate and ledger account", async () => {
    const { provider: sync, calls } = provider([
      { status: 404, body: { error: "x" } },
      { status: 201, body: fixtures.invoiceCreated },
    ]);

    const result = await sync.push(request("invoice", invoice));

    expect(result.remoteId).toBe("200");
    expect(calls[0]?.url).toContain(
      "/sales_invoices/find_by_reference/2026-001.json",
    );
    expect(calls[1]?.body).toEqual({
      sales_invoice: {
        contact_id: "100",
        reference: "2026-001",
        invoice_date: "2026-12-01",
        currency: "EUR",
        prices_are_incl_tax: false,
        payment_conditions_id: "pc-1",
        details_attributes: [
          {
            description: "Work",
            price: "50.00",
            amount: "2",
            tax_rate_id: "tax-21",
            ledger_account_id: "9001",
          },
        ],
      },
    });
  });

  it("updates the invoice a retried create already made", async () => {
    const { provider: sync, calls } = provider([
      { body: fixtures.invoiceCreated },
      { body: fixtures.invoiceCreated },
    ]);

    const result = await sync.push(request("invoice", invoice));

    expect(result.remoteId).toBe("200");
    expect(calls[1]?.method).toBe("PATCH");
    expect(calls[1]?.url).toContain("/sales_invoices/200.json");
  });

  it("sends the invoice after creating it when asked to", async () => {
    const { provider: sync, calls } = provider(
      [
        { status: 404, body: {} },
        { status: 201, body: fixtures.invoiceCreated },
        { body: fixtures.invoiceCreated },
      ],
      "Manual",
    );

    await sync.push(request("invoice", invoice));

    expect(calls[2]?.url).toContain("/sales_invoices/200/send_invoice.json");
    expect(calls[2]?.body).toEqual({
      sales_invoice_sending: { delivery_method: "Manual" },
    });
  });

  it("fails permanently for an unmapped tax rate or ledger account", async () => {
    const { provider: sync } = provider([{ status: 404, body: {} }]);

    const tax = await failure(
      sync.push(
        request("invoice", {
          ...invoice,
          lines: [{ ...invoice.lines[0], taxRate: "9" }],
        }),
      ),
    );

    const ledger = await failure(
      sync.push(
        request("invoice", {
          ...invoice,
          lines: [{ ...invoice.lines[0], ledgerAccount: "9999" }],
        }),
      ),
    );

    expect(tax.code).toBe("MONEYBIRD_TAX_RATE_UNMAPPED");
    expect(tax.kind).toBe("permanent");
    expect(ledger.code).toBe("MONEYBIRD_LEDGER_UNMAPPED");
  });

  it("fails permanently for an invalid payload", async () => {
    const { provider: sync } = provider([]);

    expect((await failure(sync.push(request("invoice", {})))).kind).toBe(
      "permanent",
    );
  });
});

describe("moneybirdSync postings", () => {
  it("posts a general journal document", async () => {
    const { provider: sync, calls } = provider([
      { status: 201, body: fixtures.journalCreated },
    ]);

    const result = await sync.push(
      request("posting", {
        date: "2026-12-01",
        description: "Rent",
        currency: "EUR",
        lines: [
          { account: "1100", debit: "100.00" },
          { account: "8000", credit: "100.00", description: "Bank" },
        ],
      }),
    );

    expect(result.remoteId).toBe("300");
    expect(calls[0]?.url).toContain(
      "/documents/general_journal_documents.json",
    );
    expect(calls[0]?.body).toEqual({
      general_journal_document: {
        reference: "Rent",
        date: "2026-12-01",
        journal_entries_attributes: [
          { ledger_account_id: "9002", debit: "100.00" },
          { ledger_account_id: "9001", credit: "100.00", description: "Bank" },
        ],
      },
    });
  });
});

describe("moneybirdSync errors", () => {
  it.each([
    [401, "unauthorized"],
    [422, "permanent"],
    [500, "transient"],
  ] as const)("maps %i to %s", async (status, kind) => {
    const { provider: sync } = provider([
      { status, body: { error: { message: "nope" } } },
    ]);

    const error = await failure(
      sync.push(request("contact", { name: "A" }, { remoteId: "1" })),
    );

    expect(error.kind).toBe(kind);
    expect(error.message).toBe("nope");
  });

  it("holds back the connection on a 429 with the reset time", async () => {
    const { provider: sync } = provider([
      { status: 429, body: {}, headers: { "retry-after": "45" } },
    ]);

    const error = await failure(
      sync.push(request("contact", { name: "A" }, { remoteId: "1" })),
    );

    expect(error.kind).toBe("rate_limited");
    expect(error.scope).toBe("connection");
    expect(error.retryAfterSeconds).toBe(45);
  });

  it("reads a ratelimit-reset epoch", async () => {
    const reset = String(Math.floor(Date.now() / 1000) + 120);

    const { provider: sync } = provider([
      { status: 429, body: {}, headers: { "ratelimit-reset": reset } },
    ]);

    const error = await failure(
      sync.push(request("contact", { name: "A" }, { remoteId: "1" })),
    );

    expect(error.retryAfterSeconds).toBeGreaterThan(100);
    expect(error.retryAfterSeconds).toBeLessThanOrEqual(120);
  });

  it("treats a network failure as transient", async () => {
    const sync = moneybirdSync({
      token: () => "t",
      fetch: () => Promise.reject(new TypeError("down")),
    });

    const error = await failure(
      sync.push(request("contact", { name: "A" }, { remoteId: "1" })),
    );

    expect(error.kind).toBe("transient");
  });

  it("needs the administration id", async () => {
    const sync = moneybirdSync({ token: () => "t" });

    const error = await failure(
      sync.push(
        request(
          "contact",
          { name: "A" },
          { connection: { ...connection, settings: {} } },
        ),
      ),
    );

    expect(error.code).toBe("MONEYBIRD_ADMINISTRATION_MISSING");
  });
});

describe("moneybirdSync payment status", () => {
  it("pulls payment states page by page", async () => {
    const sync = moneybirdSync({
      token: () => "t",
      fetch: fakeFetch([{ body: fixtures.salesInvoices }]).fetch,
      pageSize: 4,
    });

    const page = await sync.pull?.({
      connection,
      stream: "payments",
      cursor: null,
    });

    expect(page?.done).toBe(false);
    expect(page?.cursor).toEqual({ page: 2 });
    expect(page?.items.map((item) => item.data)).toEqual([
      {
        invoiceRemoteId: "200",
        state: "paid",
        paid: "121.0",
        currency: "EUR",
        paidOn: "2026-12-05",
      },
      {
        invoiceRemoteId: "201",
        state: "partially_paid",
        paid: "20.0",
        currency: "EUR",
      },
      { invoiceRemoteId: "202", state: "open", paid: "0.0", currency: "EUR" },
      { invoiceRemoteId: "203", state: "void", paid: "0.0", currency: "EUR" },
    ]);
  });

  it("finishes on a short page and queries the filter and page", async () => {
    const { provider: sync, calls } = provider([{ body: [] }]);

    const page = await sync.pull?.({
      connection,
      stream: "payments",
      cursor: { page: 3 },
    });

    expect(page?.done).toBe(true);
    expect(calls[0]?.url).toContain("page=3");
    expect(calls[0]?.url).toContain("per_page=100");
  });

  it("refuses an unknown stream", async () => {
    const { provider: sync } = provider([]);

    expect(
      (
        await failure(
          sync.pull?.({ connection, stream: "x", cursor: null }) ??
            Promise.resolve(),
        )
      ).code,
    ).toBe("MONEYBIRD_STREAM_UNKNOWN");
  });
});

describe("listMoneybirdLedgerAccounts", () => {
  it("lists the accounts that have an id", async () => {
    const { fetch, calls } = fakeFetch([{ body: fixtures.ledgerAccounts }]);

    const accounts = await listMoneybirdLedgerAccounts({
      token: "t",
      administrationId: "42",
      fetch,
    });

    expect(calls[0]?.url).toBe(
      "https://moneybird.com/api/v2/42/ledger_accounts.json",
    );
    expect(accounts).toEqual([
      { id: "9001", name: "Omzet", type: "revenue", code: "8000" },
      { id: "9002", name: "Huur", type: "expenses" },
    ]);
  });
});
