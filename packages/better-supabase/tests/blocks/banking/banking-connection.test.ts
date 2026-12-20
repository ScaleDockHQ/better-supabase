import { Temporal } from "temporal-polyfill";
import { describe, expect, it } from "vitest";

import type {
  BankFeedProvider,
  BankLinkResult,
} from "../../../src/blocks/banking/provider.ts";
import type { BankTransactionInput } from "../../../src/blocks/banking/statement.ts";

import { createBanking } from "../../../src/blocks/banking/index.ts";
import { money } from "../../../src/commerce/money.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult } from "../../../src/core/result.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-10-30T10:00:00Z";
const REF = { provider: "memory", secret: "s1", tenant: "org-1" };

const STATEMENT = {
  id: "s1",
  organizationId: "org-1",
  accountId: "a1",
  reference: "x",
  fromOn: "2026-10-01",
  untilOn: "2026-10-01",
  openingBalance: "0",
  closingBalance: "0",
  currency: "EUR",
  format: "feed",
  importedBy: "u1",
  createdAt: AT,
};

const CONNECTION = {
  id: "c1",
  organizationId: "org-1",
  accountId: "a1",
  provider: "ponto",
  providerRef: "acc-1",
  credentialRef: REF,
  status: "active",
  createdAt: AT,
  updatedAt: AT,
};

const TX: BankTransactionInput = {
  externalId: "f1",
  bookedOn: "2026-10-02",
  amount: money(-500n, "EUR"),
};

type Page = { transactions: BankTransactionInput[]; nextCursor?: string };

function bank(
  results: Record<string, (args: Record<string, unknown>) => unknown>,
) {
  const t = fieldsTransport(results);

  return { t, banking: createBanking({ transport: t, tenant: "org-1" }) };
}

function provider(over: Partial<BankFeedProvider> = {}): BankFeedProvider {
  return {
    apiVersion: 1,
    name: "ponto",
    startLink: () =>
      AsyncResult.ok({ redirectUrl: "u", state: "s", session: "" }),
    renewConsent: () =>
      AsyncResult.ok({ redirectUrl: "u", state: "s", session: "" }),
    finishLink: () => AsyncResult.err(dbError("unexpected", "unused")),
    transactions: () => AsyncResult.ok({ transactions: [] }),
    ...over,
  };
}

const link = (accounts: BankLinkResult["accounts"]) =>
  provider({
    finishLink: () =>
      AsyncResult.ok({
        credentialRef: REF,
        accounts,
        consentExpiresAt: "2027-01-01T00:00:00.000Z",
      }),
  });

const errorOf = (result: { ok: boolean; error?: unknown }) =>
  result.ok ? undefined : result.error;

const sync = (
  banking: ReturnType<typeof bank>["banking"],
  p: BankFeedProvider,
  extra: {
    since?: Temporal.PlainDate;
    overlapDays?: number;
    maxPages?: number;
  } = {},
) => banking.syncConnection({ accountId: "a1", provider: p, ...extra });

const upserts = (t: ReturnType<typeof bank>["t"]) =>
  t.calls.filter(([fn]) => fn === "upsert_bank_connection").map(([, a]) => a);

describe("bank connections", () => {
  it("reads, disconnects and lists expiring connections", async () => {
    const { t, banking } = bank({
      get_bank_connection: () => null,
      delete_bank_connection: () => null,
      notify_bank_consents: () => [CONNECTION],
    });

    expect(await banking.connection("a1").orThrow()).toBeUndefined();

    await banking.disconnect("a1").orThrow();

    const expiring = await banking.notifyExpiringConsents().orThrow();

    await banking.notifyExpiringConsents({ withinDays: 3 }).orThrow();

    expect(expiring[0]?.providerRef).toBe("acc-1");
    expect(t.calls.slice(2).map(([, a]) => a)).toEqual([
      { within_days: 14 },
      { within_days: 3 },
    ]);
  });

  it("starts and renews a consent, passing the state only when given", async () => {
    const seen: unknown[] = [];

    const p = provider({
      startLink: (input) => {
        seen.push(input);

        return AsyncResult.ok({ redirectUrl: "u", state: "s", session: "" });
      },
      renewConsent: (input) => {
        seen.push(input);

        return AsyncResult.ok({ redirectUrl: "u", state: "s", session: "" });
      },
    });

    const { banking } = bank({ get_bank_connection: () => CONNECTION });

    await banking
      .startLink({ provider: p, credentialRef: REF, redirectUri: "r" })
      .orThrow();
    await banking
      .startLink({
        provider: p,
        credentialRef: REF,
        redirectUri: "r",
        state: "st",
      })
      .orThrow();
    await banking
      .renewConsent({ accountId: "a1", provider: p, redirectUri: "r" })
      .orThrow();
    await banking
      .renewConsent({
        accountId: "a1",
        provider: p,
        redirectUri: "r",
        state: "st",
      })
      .orThrow();

    expect(seen).toEqual([
      { credentialRef: REF, redirectUri: "r" },
      { credentialRef: REF, redirectUri: "r", state: "st" },
      {
        connection: { providerRef: "acc-1", credentialRef: REF },
        redirectUri: "r",
      },
      {
        connection: { providerRef: "acc-1", credentialRef: REF },
        redirectUri: "r",
        state: "st",
      },
    ]);
  });

  it.each([
    ["is missing", null, "BANK_CONNECTION_NOT_FOUND"],
    [
      "belongs to another provider",
      { ...CONNECTION, provider: "other" },
      "BANK_CONNECTION_PROVIDER_MISMATCH",
    ],
    [
      "has no usable credential ref",
      { ...CONNECTION, credentialRef: null },
      "BANK_CONNECTION_PROVIDER_MISMATCH",
    ],
  ])(
    "refuses a renewal and a sync when the connection %s",
    async (_n, row, hint) => {
      const { banking } = bank({ get_bank_connection: () => row });

      const renewed = await banking.renewConsent({
        accountId: "a1",
        provider: provider(),
        redirectUri: "r",
      });

      expect(errorOf(renewed)).toMatchObject({ hint });
      expect(errorOf(await sync(banking, provider()))).toMatchObject({ hint });
    },
  );

  it("passes on a failed connection read", async () => {
    const { banking } = bank({
      get_bank_connection: () => ({ ...CONNECTION, status: "weird" }),
    });

    expect((await sync(banking, provider())).ok).toBe(false);
  });
});

describe("finishLink", () => {
  const finish = (
    banking: ReturnType<typeof bank>["banking"],
    p: BankFeedProvider,
    accountRef?: string,
  ) =>
    banking.finishLink({
      accountId: "a1",
      provider: p,
      credentialRef: REF,
      callback: "https://app.test/cb",
      session: "{}",
      state: "s",
      ...(accountRef === undefined ? {} : { accountRef }),
    });

  it("saves the one shared account, or the one named", async () => {
    const { t, banking } = bank({ upsert_bank_connection: () => CONNECTION });
    const one = [{ ref: "acc-1", currency: "EUR" }];
    const two = [...one, { ref: "acc-2", currency: "EUR" }];

    const single = await finish(banking, link(one)).orThrow();
    const named = await finish(banking, link(two), "acc-2").orThrow();

    expect(single.accounts).toEqual(one);
    expect(named.connection.id).toBe("c1");
    expect(upserts(t)).toMatchObject([
      { connection: { providerRef: "acc-1", status: "active", cursor: null } },
      { connection: { providerRef: "acc-2" } },
    ]);
  });

  it.each([
    [
      "several accounts without a choice",
      [
        { ref: "a", currency: "EUR" },
        { ref: "b", currency: "EUR" },
      ],
      undefined,
      "shared 2 accounts",
    ],
    ["no accounts", [], undefined, "shared 0 accounts"],
    [
      "an account the consent lacks",
      [{ ref: "a", currency: "EUR" }],
      "zz",
      'does not cover account "zz"',
    ],
  ])("refuses %s", async (_n, accounts, accountRef, message) => {
    const { t, banking } = bank({});
    const result = await finish(banking, link(accounts), accountRef);

    expect(errorOf(result)).toMatchObject({
      hint: "BANK_LINK_ACCOUNT_AMBIGUOUS",
      message: expect.stringContaining(message),
    });
    expect(t.calls).toEqual([]);
  });

  it("passes on a provider failure", async () => {
    const { banking } = bank({});

    expect(errorOf(await finish(banking, provider()))).toMatchObject({
      message: "unused",
    });
  });
});

describe("syncConnection", () => {
  const pages = (list: Page[]) => {
    const calls: unknown[] = [];

    return {
      calls,
      provider: provider({
        transactions: (input) => {
          calls.push(input);

          return AsyncResult.ok(list[calls.length - 1] ?? { transactions: [] });
        },
      }),
    };
  };

  const imported = () => ({ statement: STATEMENT, imported: 1, skipped: 0 });

  it("imports every page, saves the cursor and marks the sync", async () => {
    const { t, banking } = bank({
      get_bank_connection: () => ({
        ...CONNECTION,
        cursor: "c0",
        lastSyncedAt: "2026-10-20T08:00:00Z",
      }),
      import_bank_statement: imported,
      upsert_bank_connection: () => CONNECTION,
    });

    const p = pages([
      { transactions: [TX], nextCursor: "c1" },
      { transactions: [] },
    ]);

    const result = await sync(banking, p.provider, {
      overlapDays: 2,
    }).orThrow();

    expect(result).toMatchObject({ pages: 2, imported: 1, skipped: 0 });
    expect(result.statement?.id).toBe("s1");
    expect(p.calls).toMatchObject([
      { since: Temporal.PlainDate.from("2026-10-18"), cursor: "c0" },
      { since: Temporal.PlainDate.from("2026-10-18"), cursor: "c1" },
    ]);
    expect(upserts(t)).toMatchObject([
      { connection: { cursor: "c1" } },
      { connection: { cursor: null, lastSyncedAt: expect.any(String) } },
    ]);
    expect(
      t.calls.find(([fn]) => fn === "import_bank_statement")?.[1],
    ).toMatchObject({
      statement: { reference: "ponto:acc-1:2026-10-18", fromOn: "2026-10-18" },
    });
  });

  it("reads everything on a first sync and reports no statement when empty", async () => {
    const { banking } = bank({
      get_bank_connection: () => CONNECTION,
      upsert_bank_connection: () => CONNECTION,
    });

    const p = pages([{ transactions: [] }]);
    const result = await sync(banking, p.provider).orThrow();

    expect(result).toEqual({ pages: 1, imported: 0, skipped: 0 });
    expect(p.calls).toEqual([
      { connection: { providerRef: "acc-1", credentialRef: REF } },
    ]);
  });

  it("uses the since it is given over the last sync", async () => {
    const { t, banking } = bank({
      get_bank_connection: () => ({ ...CONNECTION, lastSyncedAt: AT }),
      import_bank_statement: imported,
      upsert_bank_connection: () => CONNECTION,
    });

    const since = Temporal.PlainDate.from("2026-01-01");

    await sync(banking, pages([{ transactions: [TX] }]).provider, {
      since,
    }).orThrow();

    expect(
      t.calls.find(([fn]) => fn === "import_bank_statement")?.[1],
    ).toMatchObject({ statement: { reference: "ponto:acc-1:2026-01-01" } });
  });

  it.each([
    ["an ended consent", { status: "expired" }],
    ["a consent past its end", { consentExpiresAt: "2020-01-01T00:00:00Z" }],
  ])("refuses to sync %s", async (_n, over) => {
    const { banking } = bank({
      get_bank_connection: () => ({ ...CONNECTION, ...over }),
    });

    expect(errorOf(await sync(banking, provider()))).toMatchObject({
      kind: "forbidden",
      hint: "BANK_CONSENT_EXPIRED",
    });
  });

  it("stops when the provider keeps returning pages", async () => {
    const { banking } = bank({
      get_bank_connection: () => CONNECTION,
      import_bank_statement: imported,
      upsert_bank_connection: () => CONNECTION,
    });

    const endless = provider({
      transactions: () =>
        AsyncResult.ok({ transactions: [TX], nextCursor: "n" }),
    });

    expect(
      errorOf(await sync(banking, endless, { maxPages: 2 })),
    ).toMatchObject({ hint: "BANK_FEED_PAGES_EXCEEDED" });
  });

  it.each([
    ["the provider", { get_bank_connection: () => CONNECTION }, "boom"],
    [
      "the import",
      {
        get_bank_connection: () => CONNECTION,
        import_bank_statement: () => {
          throw new Error("import failed");
        },
      },
      "import failed",
    ],
    [
      "saving the cursor",
      {
        get_bank_connection: () => CONNECTION,
        import_bank_statement: imported,
        upsert_bank_connection: () => {
          throw new Error("save failed");
        },
      },
      "save failed",
    ],
  ])("passes on a failure from %s", async (name, results, message) => {
    const { banking } = bank(results);

    const p =
      name === "the provider"
        ? provider({
            transactions: () => AsyncResult.err(dbError("unexpected", "boom")),
          })
        : pages([{ transactions: [TX] }]).provider;

    expect(errorOf(await sync(banking, p))).toMatchObject({
      message: expect.stringContaining(message),
    });
  });
});

describe("review queue and payments", () => {
  it("fails the review queue when a suggestion lookup fails", async () => {
    const { banking } = bank({
      list_bank_transactions: () => [
        {
          id: "t1",
          organizationId: "org-1",
          accountId: "a1",
          bookedOn: "2026-10-01",
          amount: "1",
          currency: "EUR",
          externalId: "x",
          status: "unmatched",
          matches: [],
          createdAt: AT,
          updatedAt: AT,
        },
      ],
      suggest_bank_matches: () => {
        throw new Error("suggest failed");
      },
    });

    expect(
      errorOf(await banking.reviewQueue({ accountId: "a1" })),
    ).toMatchObject({ message: expect.stringContaining("suggest failed") });
  });

  it("fails payBatch when the SEPA file can't be built", async () => {
    const { banking } = bank({
      pay_payment_batch: () => ({
        batch: {
          id: "b1",
          organizationId: "org-1",
          accountId: "a1",
          reference: "r",
          messageId: "m",
          dueBy: "2026-11-05",
          executionOn: "2026-11-02",
          currency: "EUR",
          total: "0",
          itemCount: 0,
          status: "posted",
          createdAt: AT,
          items: [],
        },
        accounts: [],
      }),
    });

    const result = await banking.payBatch({
      accountId: "a1",
      dueBy: Temporal.PlainDate.from("2026-11-05"),
      creditors: {},
      sepa: {},
    });

    expect(errorOf(result)).toMatchObject({ hint: "SEPA_EXPORT_INVALID" });
  });
});
