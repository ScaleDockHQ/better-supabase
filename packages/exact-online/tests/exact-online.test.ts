import type {
  SyncConnectionInfo,
  SyncPushRequest,
} from "better-supabase/blocks/sync";

import { SyncProviderError } from "better-supabase/blocks/sync";
import { describe, expect, it } from "vitest";

import { exactOnlineSync } from "../src/index.ts";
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
  provider: "exact-online",
  credentialRef: null,
  scopes: [],
  settings: {
    division: 7,
    salesJournal: "70",
    generalJournal: "90",
    vatCodes: { "21": "2" },
    ledgerAccounts: { "8000": fx.GL_ID, "1100": fx.GL_BANK },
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
  contactRemoteId: fx.ACCOUNT_ID,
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

const setup = (answers: readonly Answer[], tokens: string[] = []) => {
  const { fetch, calls } = fakeFetch(answers);

  return {
    calls,
    provider: exactOnlineSync({
      accessToken:
        () =>
        ({ refresh }) => {
          const token = refresh ? "fresh" : "stale";

          tokens.push(token);

          return token;
        },
      fetch,
      now: () => 1_000_000,
    }),
  };
};

describe("exactOnlineSync accounts", () => {
  it("creates an account in the configured division", async () => {
    const { provider, calls } = setup([{ body: fx.accountCreated }]);

    const result = await provider.push(
      request("contact", {
        name: "Acme BV",
        reference: "C9",
        address: { city: "Utrecht" },
      }),
    );

    expect(result).toEqual({ remoteId: fx.ACCOUNT_ID });
    expect(calls[0]?.url).toBe(
      "https://start.exactonline.nl/api/v1/7/crm/Accounts",
    );
    expect(calls[0]?.method).toBe("POST");
    expect(calls[0]?.body).toEqual({
      Name: "Acme BV",
      Status: "C",
      Code: "C9",
      City: "Utrecht",
    });
    expect(calls[0]?.headers.get("authorization")).toBe("Bearer stale");
  });

  it("updates a known account with PUT", async () => {
    const { provider, calls } = setup([{ status: 204 }]);

    await provider.push(
      request("contact", { name: "A" }, { remoteId: fx.ACCOUNT_ID }),
    );

    expect(calls[0]?.method).toBe("PUT");
    expect(calls[0]?.url).toContain(`crm/Accounts(guid'${fx.ACCOUNT_ID}')`);
  });

  it("refuses a remote id that is not a GUID", async () => {
    const { provider } = setup([]);

    const error = await failure(
      provider.push(request("contact", { name: "A" }, { remoteId: "1')/x" })),
    );

    expect(error.code).toBe("EXACT_ID_INVALID");
  });

  it("looks the division up with Me when none is set", async () => {
    const { fetch, calls } = fakeFetch([
      { body: fx.me },
      { body: fx.accountCreated },
    ]);

    const provider = exactOnlineSync({ accessToken: () => () => "t", fetch });

    await provider.push(
      request(
        "contact",
        { name: "A" },
        { connection: { ...connection, settings: {} } },
      ),
    );

    expect(calls[0]?.url).toContain("/api/v1/current/Me");
    expect(calls[1]?.url).toContain("/api/v1/7/crm/Accounts");
  });

  it("refuses a division that is not a number", async () => {
    const { provider } = setup([]);

    const error = await failure(
      provider.push(
        request(
          "contact",
          { name: "A" },
          { connection: { ...connection, settings: { division: "7/x" } } },
        ),
      ),
    );

    expect(error.code).toBe("EXACT_DIVISION_INVALID");
  });
});

describe("exactOnlineSync invoices", () => {
  it("creates a sales invoice with mapped VAT code and GL account", async () => {
    const { provider, calls } = setup([
      { body: fx.noInvoice },
      { body: fx.invoiceCreated },
    ]);

    const result = await provider.push(request("invoice", invoice));

    expect(result.remoteId).toBe(fx.INVOICE_ID);
    expect(decodeURIComponent(calls[0]?.url ?? "")).toContain(
      "$filter=YourRef eq '2026-001'",
    );
    expect(calls[1]?.url).toBe(
      "https://start.exactonline.nl/api/v1/7/salesinvoice/SalesInvoices",
    );
    expect(calls[1]?.body).toEqual({
      OrderedBy: fx.ACCOUNT_ID,
      Journal: "70",
      Currency: "EUR",
      InvoiceDate: "2026-12-01T00:00:00",
      YourRef: "2026-001",
      Description: "2026-001",
      SalesInvoiceLines: [
        {
          Description: "Work",
          Quantity: 2,
          UnitPrice: 50,
          GLAccount: fx.GL_ID,
          VATCode: "2",
        },
      ],
    });
  });

  it("returns the invoice a retried create already made", async () => {
    const { provider, calls } = setup([{ body: fx.foundInvoice }]);
    const result = await provider.push(request("invoice", invoice));

    expect(result.remoteId).toBe(fx.INVOICE_ID);
    expect(calls).toHaveLength(1);
  });

  it("leaves a synced invoice alone", async () => {
    const { provider, calls } = setup([]);

    const result = await provider.push(
      request("invoice", invoice, { remoteId: fx.INVOICE_ID }),
    );

    expect(result.remoteId).toBe(fx.INVOICE_ID);
    expect(calls).toHaveLength(0);
  });

  it("fails permanently for a missing journal or unmapped VAT or account", async () => {
    const { provider } = setup([]);
    const settings = connection.settings;

    const noJournal = await failure(
      provider.push(
        request("invoice", invoice, {
          connection: {
            ...connection,
            settings: { ...settings, salesJournal: undefined },
          },
        }),
      ),
    );

    const vat = await failure(
      provider.push(
        request("invoice", {
          ...invoice,
          lines: [{ ...invoice.lines[0], taxRate: "9" }],
        }),
      ),
    );

    const ledger = await failure(
      provider.push(
        request("invoice", {
          ...invoice,
          lines: [{ ...invoice.lines[0], ledgerAccount: "1" }],
        }),
      ),
    );

    const none = await failure(
      provider.push(
        request("invoice", {
          ...invoice,
          lines: [
            { description: "x", quantity: "1", unitPrice: "1", taxRate: "21" },
          ],
        }),
      ),
    );

    expect(noJournal.code).toBe("EXACT_JOURNAL_MISSING");
    expect(vat.code).toBe("EXACT_VAT_UNMAPPED");
    expect(ledger.code).toBe("EXACT_LEDGER_UNMAPPED");
    expect(none.code).toBe("EXACT_LEDGER_MISSING");
  });
});

describe("exactOnlineSync postings", () => {
  it("posts a journal entry with signed amounts", async () => {
    const { provider, calls } = setup([{ body: fx.entryCreated }]);

    const result = await provider.push(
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

    expect(result.remoteId).toBe("55555555-5555-5555-5555-555555555555");
    expect(calls[0]?.url).toContain(
      "generaljournalentry/GeneralJournalEntries",
    );
    expect(calls[0]?.body).toMatchObject({
      JournalCode: "90",
      EntryDate: "2026-12-01T00:00:00",
      GeneralJournalEntryLines: [
        { GLAccount: fx.GL_BANK, AmountFC: 100, Description: "Rent" },
        { GLAccount: fx.GL_ID, AmountFC: -100, Description: "Bank" },
      ],
    });
  });
});

describe("exactOnlineSync tokens and errors", () => {
  it("refreshes the token once after a 401 and retries", async () => {
    const tokens: string[] = [];

    const { provider, calls } = setup(
      [{ status: 401, body: {} }, { body: fx.accountCreated }],
      tokens,
    );

    await provider.push(request("contact", { name: "A" }));

    expect(tokens).toEqual(["stale", "fresh"]);
    expect(calls[1]?.headers.get("authorization")).toBe("Bearer fresh");
  });

  it("is unauthorized when the refreshed token is refused too", async () => {
    const { provider } = setup([
      { status: 401, body: {} },
      { status: 401, body: {} },
    ]);

    expect(
      (await failure(provider.push(request("contact", { name: "A" })))).kind,
    ).toBe("unauthorized");
  });

  it("waits for the minutely reset on a 429", async () => {
    const { provider } = setup([
      {
        status: 429,
        body: { error: { message: { value: "Too many requests" } } },
        headers: {
          "x-ratelimit-minutely-remaining": "0",
          "x-ratelimit-minutely-reset": String(1_000_000 + 25_000),
          "x-ratelimit-remaining": "4000",
          "x-ratelimit-reset": String(1_000_000 + 9_000_000),
        },
      },
    ]);

    const error = await failure(
      provider.push(request("contact", { name: "A" })),
    );

    expect(error.kind).toBe("rate_limited");
    expect(error.scope).toBe("connection");
    expect(error.retryAfterSeconds).toBe(25);
    expect(error.message).toBe("Too many requests");
  });

  it("waits for the daily reset when the daily limit is spent", async () => {
    const { provider } = setup([
      {
        status: 429,
        body: {},
        headers: {
          "x-ratelimit-minutely-reset": String(1_000_000 + 25_000),
          "x-ratelimit-remaining": "0",
          "x-ratelimit-reset": String(1_000_000 + 3_600_000),
        },
      },
    ]);

    const error = await failure(
      provider.push(request("contact", { name: "A" })),
    );

    expect(error.retryAfterSeconds).toBe(3600);
  });

  it("falls back to Retry-After", async () => {
    const { provider } = setup([
      { status: 429, body: {}, headers: { "retry-after": "12" } },
    ]);

    expect(
      (await failure(provider.push(request("contact", { name: "A" }))))
        .retryAfterSeconds,
    ).toBe(12);
  });

  it.each([
    [403, "unauthorized"],
    [400, "permanent"],
    [503, "transient"],
  ] as const)("maps %i to %s", async (status, kind) => {
    const { provider } = setup([{ status, body: {} }]);

    expect(
      (await failure(provider.push(request("contact", { name: "A" })))).kind,
    ).toBe(kind);
  });

  it("treats a network failure as transient", async () => {
    const provider = exactOnlineSync({
      accessToken: () => () => "t",
      fetch: () => Promise.reject(new TypeError("down")),
    });

    expect(
      (await failure(provider.push(request("contact", { name: "A" })))).kind,
    ).toBe("transient");
  });
});

describe("exactOnlineSync open receivables", () => {
  it("reports open items and follows the next link", async () => {
    const next =
      "https://start.exactonline.nl/api/v1/7/read/financial/ReceivablesList?$skiptoken=1";

    const { provider, calls } = setup([{ body: fx.receivablesPage(next) }]);

    const page = await provider.pull?.({
      connection,
      stream: "payments",
      cursor: null,
    });

    expect(calls[0]?.url).toContain("read/financial/ReceivablesList");
    expect(page?.done).toBe(false);
    expect(page?.cursor).toEqual({ next });
    expect(page?.items).toEqual([
      {
        entity: "payment_status",
        remoteId: fx.INVOICE_ID,
        data: {
          invoiceRemoteId: fx.INVOICE_ID,
          state: "open",
          paid: "0",
          outstanding: "121",
          currency: "EUR",
        },
      },
    ]);
  });

  it("follows a stored next link and finishes on the last page", async () => {
    const next =
      "https://start.exactonline.nl/api/v1/7/read/financial/ReceivablesList?$skiptoken=1";

    const { provider, calls } = setup([{ body: fx.receivablesPage() }]);

    const page = await provider.pull?.({
      connection,
      stream: "payments",
      cursor: { next },
    });

    expect(calls[0]?.url).toBe(next);
    expect(page?.done).toBe(true);
  });

  it("refuses a next link to another host", async () => {
    const { provider } = setup([]);

    const error = await failure(
      provider.pull?.({
        connection,
        stream: "payments",
        cursor: { next: "https://evil.example/x" },
      }) ?? Promise.resolve(),
    );

    expect(error.code).toBe("EXACT_HOST_REFUSED");
  });

  it("refuses an unknown stream", async () => {
    const { provider } = setup([]);

    const error = await failure(
      provider.pull?.({ connection, stream: "x", cursor: null }) ??
        Promise.resolve(),
    );

    expect(error.code).toBe("EXACT_STREAM_UNKNOWN");
  });
});
