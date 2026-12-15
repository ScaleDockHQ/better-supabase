import { describe, expect, it } from "vitest";

import type { SyncPushRequest } from "../../../src/blocks/sync/provider.ts";

import {
  ACCOUNTING_PAYMENT_STREAM,
  invoiceTotal,
  isAccountingEntity,
  memoryAccountingProvider,
  parseAccountingContact,
  parseAccountingInvoice,
  parseAccountingPosting,
  getLedgerAccounts,
  retryAfterSecondsOf,
  syncErrorOfStatus,
} from "../../../src/blocks/sync/accounting.ts";
import { SyncProviderError } from "../../../src/blocks/sync/provider.ts";

const invoice = {
  number: "2026-001",
  contactRemoteId: "C-1",
  issueDate: "2026-12-01",
  dueDate: "2026-12-31",
  currency: "EUR",
  lines: [
    { description: "Work", quantity: 2, unitPrice: "50.00", taxRate: "21" },
  ],
};

const connection = {
  id: "conn",
  organizationId: "org",
  provider: "memory-accounting",
  credentialRef: null,
  scopes: [],
  settings: {},
  conflictPolicy: {},
  termsAcceptedAt: undefined,
} as const;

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
  idempotencyKey: "key-1",
  attempt: 1,
  force: false,
  ...extra,
});

describe("accounting payload readers", () => {
  it("reads a contact and drops empty fields", () => {
    const result = parseAccountingContact({
      name: "Acme BV",
      email: "  ",
      vatNumber: "NL123456789B01",
      address: { city: "Utrecht", street: "" },
    });

    expect(result.data).toEqual({
      name: "Acme BV",
      vatNumber: "NL123456789B01",
      address: { city: "Utrecht" },
    });
  });

  it("refuses a contact without a name", () => {
    const result = parseAccountingContact({ email: "a@b.nl" });

    expect(result.error?.kind).toBe("invalid_input");
    expect(result.error?.hint).toBe("SYNC_ACCOUNTING_PAYLOAD_INVALID");
  });

  it("reads an invoice and turns numbers into decimal strings", () => {
    const result = parseAccountingInvoice(invoice);

    expect(result.data?.lines[0]?.quantity).toBe("2");
    expect(invoiceTotal(result.data?.lines ?? [])).toBe(121_000_000n);
  });

  it("refuses an invoice with a bad date, currency or line", () => {
    expect(
      parseAccountingInvoice({ ...invoice, dueDate: "31-12-2026" }).ok,
    ).toBe(false);
    expect(parseAccountingInvoice({ ...invoice, currency: "eur" }).ok).toBe(
      false,
    );
    expect(parseAccountingInvoice({ ...invoice, lines: [] }).ok).toBe(false);
    expect(
      parseAccountingInvoice({
        ...invoice,
        lines: [
          { description: "x", quantity: "a", unitPrice: "1", taxRate: "0" },
        ],
      }).ok,
    ).toBe(false);
  });

  it("reads a balanced posting and refuses an unbalanced one", () => {
    const base = {
      date: "2026-12-01",
      description: "Rent",
      currency: "EUR",
      lines: [
        { account: "4000", debit: "100.00" },
        { account: "1100", credit: "100.00" },
      ],
    };

    expect(parseAccountingPosting(base).ok).toBe(true);
    expect(
      parseAccountingPosting({
        ...base,
        lines: [
          { account: "4000", debit: "100.00" },
          { account: "1100", credit: "99.99" },
        ],
      }).ok,
    ).toBe(false);
    expect(
      parseAccountingPosting({
        ...base,
        lines: [
          { account: "4000", debit: "1", credit: "1" },
          { account: "1100", credit: "0" },
        ],
      }).ok,
    ).toBe(false);
  });

  it("reads the ledger account map from settings", () => {
    expect(
      getLedgerAccounts({
        ledgerAccounts: { "8000": 123, "4000": "abc", x: "" },
      }),
    ).toEqual({ "8000": "123", "4000": "abc" });
    expect(getLedgerAccounts({})).toEqual({});
  });

  it("knows the accounting entities", () => {
    expect(isAccountingEntity("invoice")).toBe(true);
    expect(isAccountingEntity("order")).toBe(false);
  });
});

describe("syncErrorOfStatus", () => {
  it.each([
    [401, "unauthorized"],
    [403, "unauthorized"],
    [409, "conflict"],
    [429, "rate_limited"],
    [503, "transient"],
    [422, "permanent"],
  ] as const)("maps %i to %s", (status, kind) => {
    expect(syncErrorOfStatus(status, "x").kind).toBe(kind);
  });

  it("carries the retry delay and scope", () => {
    const error = syncErrorOfStatus(429, "slow", {
      retryAfterSeconds: 60,
      scope: "connection",
    });

    expect(error.retryAfterSeconds).toBe(60);
    expect(error.scope).toBe("connection");
  });
});

describe("retryAfterSecondsOf", () => {
  it("reads seconds and dates", () => {
    expect(retryAfterSecondsOf("30")).toBe(30);
    expect(
      retryAfterSecondsOf(
        "Thu, 01 Jan 2026 00:01:00 GMT",
        Date.UTC(2026, 0, 1),
      ),
    ).toBe(60);
    expect(retryAfterSecondsOf("soon")).toBeUndefined();
    expect(retryAfterSecondsOf(null)).toBeUndefined();
  });
});

describe("memoryAccountingProvider", () => {
  it("returns the same remote id for the same idempotency key", async () => {
    const provider = memoryAccountingProvider();
    const first = await provider.push(request("contact", { name: "Acme" }));
    const again = await provider.push(request("contact", { name: "Acme" }));

    expect(again.remoteId).toBe(first.remoteId);
    expect(provider.pushed).toHaveLength(2);
  });

  it("fails an invalid payload as permanent", async () => {
    const provider = memoryAccountingProvider();

    const failure = await provider
      .push(request("invoice", {}))
      .catch((error: unknown) => error);

    expect(failure).toBeInstanceOf(SyncProviderError);
    expect((failure as SyncProviderError).kind).toBe("permanent");
  });

  it("fails an unknown entity as permanent", async () => {
    const failure = await memoryAccountingProvider()
      .push(request("order", {}))
      .catch((error: unknown) => error);

    expect((failure as SyncProviderError).code).toBe(
      "SYNC_ACCOUNTING_ENTITY_UNKNOWN",
    );
  });

  it("reports payments on the payments stream", async () => {
    const provider = memoryAccountingProvider();
    const { remoteId } = await provider.push(request("invoice", invoice));

    provider.recordPayment({
      invoiceRemoteId: remoteId,
      paid: "50.00",
      paidOn: "2026-12-05",
    });
    provider.recordPayment({ invoiceRemoteId: remoteId, paid: "121.00" });

    const page = await provider.pull?.({
      connection,
      stream: ACCOUNTING_PAYMENT_STREAM,
      cursor: null,
    });

    expect(page?.done).toBe(true);
    expect(page?.items[0]?.data).toMatchObject({
      invoiceRemoteId: remoteId,
      state: "paid",
      paid: "121.00",
    });
  });

  it("refuses an unknown stream", async () => {
    const failure = await memoryAccountingProvider()
      .pull?.({ connection, stream: "nope", cursor: null })
      .catch((error: unknown) => error);

    expect(failure).toBeInstanceOf(SyncProviderError);
  });
});
