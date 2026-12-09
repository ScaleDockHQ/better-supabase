import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { CredentialProvider } from "../../../src/credentials/provider.ts";
import type { PgliteConnection } from "../../../src/lite/runtime.ts";
import type { SqlClient } from "../../../src/postgres/executor.ts";

import {
  createBanking,
  parseCamt053,
  pontoProvider,
} from "../../../src/blocks/banking/index.ts";
import { sqlTransport } from "../../../src/core/block-transport.ts";
import { ok, AsyncResult } from "../../../src/core/result.ts";
import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { fakeFetch } from "../../cli/fixtures/fake-fetch.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const BOOT = { timeout: 120_000 };

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const SERVICE = `
select set_config('request.jwt.claims', '{"role":"service_role"}', false);
select set_config('request.jwt.claim.role', 'service_role', false);
`;

const CAMT = `<?xml version="1.0" encoding="UTF-8"?>
<Document xmlns="urn:iso:std:iso:20022:tech:xsd:camt.053.001.02">
  <BkToCstmrStmt>
    <GrpHdr><MsgId>MSG-1</MsgId><CreDtTm>2026-10-03T06:00:00</CreDtTm></GrpHdr>
    <Stmt>
      <Id>STMT-OCT</Id>
      <FrToDt><FrDtTm>2026-10-01T00:00:00</FrDtTm><ToDtTm>2026-10-02T23:59:59</ToDtTm></FrToDt>
      <Acct><Id><IBAN>NL91ABNA0417164300</IBAN></Id><Ccy>EUR</Ccy></Acct>
      <Ntry>
        <Amt Ccy="EUR">242.00</Amt><CdtDbtInd>CRDT</CdtDbtInd>
        <Sts>BOOK</Sts>
        <BookgDt><Dt>2026-10-01</Dt></BookgDt>
        <AcctSvcrRef>BANK-0001</AcctSvcrRef>
        <NtryDtls><TxDtls>
          <Refs><EndToEndId>E2E-42</EndToEndId></Refs>
          <RmtInf><Strd><CdtrRefInf><Ref>RF73INV20260042</Ref></CdtrRefInf></Strd></RmtInf>
        </TxDtls></NtryDtls>
      </Ntry>
      <Ntry>
        <Amt Ccy="EUR">70.55</Amt><CdtDbtInd>DBIT</CdtDbtInd>
        <Sts>BOOK</Sts>
        <BookgDt><Dt>2026-10-01</Dt></BookgDt>
        <AcctSvcrRef>BANK-0002</AcctSvcrRef>
        <NtryDtls><TxDtls>
          <RmtInf><Ustrd>Invoice 2026-118 October</Ustrd></RmtInf>
        </TxDtls></NtryDtls>
      </Ntry>
      <Ntry>
        <Amt Ccy="EUR">19.99</Amt><CdtDbtInd>DBIT</CdtDbtInd>
        <Sts>BOOK</Sts>
        <BookgDt><Dt>2026-10-02</Dt></BookgDt>
        <AcctSvcrRef>BANK-0003</AcctSvcrRef>
        <NtryDtls><TxDtls>
          <RmtInf><Ustrd>Subscription</Ustrd></RmtInf>
        </TxDtls></NtryDtls>
      </Ntry>
    </Stmt>
  </BkToCstmrStmt>
</Document>`;

const attributes = (
  amount: number,
  executionDate: string,
  extra: Record<string, unknown>,
): Record<string, unknown> => ({
  amount,
  currency: "EUR",
  executionDate,
  valueDate: executionDate,
  ...extra,
});

// Ponto answers newest first: page one holds the overlapping day, page two an
// older day.
const PAGE_ONE = {
  data: [
    {
      id: "p-1",
      type: "transaction",
      attributes: attributes(242, "2026-10-01T09:00:00.000Z", {
        counterpartName: "Acme B.V.",
        counterpartReference: "NL02RABO0123456789",
        endToEndId: "E2E-42",
        remittanceInformation: "RF73INV20260042",
        remittanceInformationType: "structured",
      }),
    },
    {
      id: "p-2",
      type: "transaction",
      attributes: attributes(-70.55, "2026-10-01T10:00:00.000Z", {
        remittanceInformation: "Invoice 2026-118 October",
        remittanceInformationType: "unstructured",
      }),
    },
  ],
  links: {
    next: "https://api.myponto.com/accounts/acc-1/transactions?page[limit]=100&page[before]=cursor-2",
  },
};

const PAGE_TWO = {
  data: [
    {
      id: "p-3",
      type: "transaction",
      attributes: attributes(-5, "2026-09-30T08:00:00.000Z", {
        remittanceInformation: "Coffee",
      }),
    },
  ],
  links: {},
};

function credentials(): CredentialProvider & {
  readonly stored: Map<string, string>;
} {
  const stored = new Map<string, string>([["client", "client-secret"]]);

  const key = (ref: { readonly [key: string]: unknown }): string =>
    String(ref["secret"]);

  return {
    apiVersion: 1,
    name: "memory",
    stored,
    getToken: (ref) =>
      AsyncResult.ok({ token: stored.get(key(ref)) ?? "", headers: {} }),
    capabilities: () => ({
      userSubjects: false,
      authorization: false,
      revoke: false,
      inbound: false,
    }),
    revoke: () => AsyncResult.ok(true),
    set: (ref, value) => {
      stored.set(key(ref), value);

      return AsyncResult.from(async () => ok(undefined));
    },
  };
}

describe("bank feed provider and file imports", BOOT, () => {
  let connection: PgliteConnection | undefined;
  let sql: SqlClient;

  const query = async <R>(text: string, params?: unknown[]): Promise<R[]> => {
    // SAFETY: PGlite's query takes parameters; the runtime type leaves them out.
    const driver = connection?.driver as unknown as {
      query(text: string, params?: unknown[]): Promise<{ rows: unknown[] }>;
    };

    // SAFETY: each caller names the row type its statement selects.
    return (await driver.query(text, params)).rows as R[];
  };

  beforeAll(async () => {
    const lite = await getLite();

    if (!lite) {
      throw new Error("@supabase/lite is a devDependency of these tests");
    }

    connection = await lite.createPgliteConnection();

    await new lite.App({
      connection,
      auth: {
        enabled: true,
        jwt_secret: "x".repeat(32),
        publishable_key: "sb_publishable_test",
        secret_key: "sb_secret_test",
      },
    }).init();

    const files = renderBlocks(["banking", "outbox"]);

    await migrateLite(connection, [
      ROLES,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) =>
          file.contents.replaceAll(
            /^create extension[^;]*(?:btree_gist|pg_jsonschema|pgmq)[^;]*;$/gimu,
            "",
          ),
        ),
    ]);

    for (const file of files.filter((each) => each.kind === "data")) {
      await connection.driver.exec(file.contents);
    }

    await connection.driver.exec(SERVICE);

    sql = {
      queryRaw: query,
      transaction: <T>(fn: (client: SqlClient) => Promise<T>) => fn(sql),
    };
  }, 120_000);

  afterAll(async () => {
    await connection?.close();
  });

  it("links an account, syncs two pages, takes an overlapping CAMT.053 file once and warns before the consent ends", async () => {
    const clock = { now: new Date("2026-10-04T12:00:00Z") };
    const secrets = credentials();

    const fake = fakeFetch((call) => {
      const url = new URL(call.url);

      if (url.pathname === "/oauth2/token") {
        return {
          body: {
            access_token: "access-1",
            refresh_token: "refresh-1",
            expires_in: 1800,
          },
        };
      }

      if (url.pathname === "/accounts") {
        return {
          body: {
            data: [
              {
                id: "acc-1",
                type: "account",
                attributes: {
                  currency: "EUR",
                  reference: "NL91ABNA0417164300",
                  referenceType: "IBAN",
                  description: "Operating",
                },
              },
            ],
          },
        };
      }

      return {
        body:
          url.searchParams.get("page[before]") === null ? PAGE_ONE : PAGE_TWO,
      };
    });

    const ponto = pontoProvider({
      clientId: "client-id",
      clientSecret: { provider: "memory", secret: "client" },
      credentials: secrets,
      fetch: fake.fetch,
      now: () => clock.now,
    });

    const banking = createBanking({
      transport: sqlTransport(sql),
      tenant: TENANT,
    });

    const account = await banking
      .saveAccount({
        input: {
          name: "Operating",
          iban: "NL91ABNA0417164300",
          currency: "EUR",
        },
      })
      .orThrow();

    const ref = { provider: "memory", secret: "ponto-1", tenant: TENANT };

    const started = await banking
      .startLink({
        provider: ponto,
        credentialRef: ref,
        redirectUri: "https://app.test/callback",
      })
      .orThrow();

    const redirect = new URL(started.redirectUrl);

    expect(redirect.searchParams.get("code_challenge_method")).toBe("S256");
    expect(redirect.searchParams.get("state")).toBe(started.state);

    const finished = await banking
      .finishLink({
        accountId: account.id,
        provider: ponto,
        credentialRef: ref,
        callback: `https://app.test/callback?code=abc&state=${started.state}`,
        session: started.session,
        state: started.state,
      })
      .orThrow();

    expect(finished.connection.providerRef).toBe("acc-1");

    expect(finished.connection.consentExpiresAt?.toString()).toBe(
      "2027-04-02T12:00:00Z",
    );

    // The refresh token is in the secret store, not in a table.
    expect(secrets.stored.get("ponto-1")).toBe("refresh-1");

    const [row] = await query<{ readonly credential_ref: unknown }>(
      "select credential_ref from better_supabase.bank_connections",
    );

    expect(JSON.stringify(row)).not.toContain("refresh-1");

    const synced = await banking
      .syncConnection({ accountId: account.id, provider: ponto })
      .orThrow();

    expect(synced).toMatchObject({ pages: 2, imported: 3, skipped: 0 });

    const [file] = await parseCamt053(CAMT);

    if (file === undefined) {
      throw new Error("The CAMT.053 file has a statement");
    }

    const overlap = await banking
      .importStatement({ accountId: account.id, statement: file })
      .orThrow();

    // The two entries of 1 October are the feed's; only the new day is added.
    expect(overlap).toMatchObject({ imported: 1, skipped: 2 });

    const again = await banking
      .importStatement({ accountId: account.id, statement: file })
      .orThrow();

    expect(again).toMatchObject({ imported: 0, skipped: 3 });

    const resynced = await banking
      .syncConnection({ accountId: account.id, provider: ponto })
      .orThrow();

    expect(resynced.imported).toBe(0);

    const [count] = await query<{ readonly n: string }>(
      "select count(*)::text as n from better_supabase.bank_transactions",
    );

    expect(count?.n).toBe("4");

    // A far-off consent is not announced; a near one is, once.
    expect(await banking.notifyExpiringConsents().orThrow()).toEqual([]);

    await query(
      "update better_supabase.bank_connections set consent_expires_at = now() + interval '10 days'",
    );

    const due = await banking.notifyExpiringConsents().orThrow();

    expect(due.map((each) => each.accountId)).toEqual([account.id]);
    expect(due[0]?.credentialRef).toBeUndefined();
    expect(await banking.notifyExpiringConsents().orThrow()).toEqual([]);

    const events = await query<{ readonly payload: Record<string, unknown> }>(
      "select payload from better_supabase.outbox_events where type = 'bank_connection.renewal_requested'",
    );

    expect(events).toHaveLength(1);
    expect(events[0]?.payload).toMatchObject({
      organizationId: TENANT,
      accountId: account.id,
      provider: "ponto",
      expired: false,
    });

    // Consenting again moves the end out and re-arms the notice.
    const renewal = await banking
      .renewConsent({
        accountId: account.id,
        provider: ponto,
        redirectUri: "https://app.test/callback",
      })
      .orThrow();

    const renewed = await banking
      .finishLink({
        accountId: account.id,
        provider: ponto,
        credentialRef: ref,
        callback: `https://app.test/callback?code=def&state=${renewal.state}`,
        session: renewal.session,
        state: renewal.state,
      })
      .orThrow();

    expect(renewed.connection.renewalNotifiedAt).toBeUndefined();
    expect(renewed.connection.status).toBe("active");
  });
});
