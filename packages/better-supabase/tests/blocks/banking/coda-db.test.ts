import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { BankFileDelivery } from "../../../src/blocks/banking/index.ts";
import type { PgliteConnection } from "../../../src/lite/runtime.ts";
import type { SqlClient } from "../../../src/postgres/executor.ts";

import {
  createBanking,
  ogmReference,
} from "../../../src/blocks/banking/index.ts";
import { sqlTransport } from "../../../src/core/block-transport.ts";
import { AsyncResult } from "../../../src/core/result.ts";
import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";
import { codaFile } from "./coda-fixture.ts";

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

const OGM = ogmReference("2026000042");
const OGM_DIGITS = OGM.replaceAll(/\D/g, "");

const FILE = codaFile([
  {
    paper: 275,
    iban: "BE68539007547034",
    openingCents: 0,
    openedOn: "011026",
    closingCents: 24_200,
    closedOn: "011026",
    movements: [
      {
        sequence: 1,
        cents: 24_200,
        valueDate: "011026",
        entryDate: "011026",
        structured: { type: "101", message: OGM_DIGITS },
        counterparty: { account: "BE02001234567890", name: "Acme B.V." },
      },
    ],
  },
]);

const delivery = (
  content: string,
  acknowledged: string[],
): BankFileDelivery => ({
  apiVersion: 1,
  name: "memory",
  files: () =>
    AsyncResult.ok({
      files: [
        { id: "f-1", name: "coda.cod", format: "coda" as const, content },
      ],
    }),
  acknowledge: (id) => {
    acknowledged.push(id);

    return AsyncResult.ok(undefined);
  },
});

describe("CODA imports and file delivery", BOOT, () => {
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

    const files = renderBlocks(["banking", "outbox", "invoices"]);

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

  it("suggests the invoice that carries the OGM and takes the same CODA file once", async () => {
    const banking = createBanking({
      transport: sqlTransport(sql),
      tenant: TENANT,
    });

    const account = await banking
      .saveAccount({
        input: { name: "Operating", iban: "BE68539007547034", currency: "EUR" },
      })
      .orThrow();

    const [created] = await query<{ readonly id: string }>(
      `select (better_supabase.create_invoice('${TENANT}', '{"title":"Work","currency":"EUR"}'::jsonb,
        '[{"description":"Work","unitAmount":"24200"}]'::jsonb) ->> 'id') as id`,
    );

    await query(
      `select better_supabase.issue_invoice('${created?.id}'::uuid, current_date)`,
    );
    await query(
      `update better_supabase.invoices set identifier = '${OGM}' where id = '${created?.id}'`,
    );

    const acknowledged: string[] = [];

    const first = await banking
      .syncDelivery({
        accountId: account.id,
        delivery: delivery(FILE, acknowledged),
      })
      .orThrow();

    const second = await banking
      .syncDelivery({
        accountId: account.id,
        delivery: delivery(FILE, acknowledged),
      })
      .orThrow();

    expect(first).toEqual({ files: 1, imported: 1, skipped: 0 });
    expect(second).toEqual({ files: 1, imported: 0, skipped: 1 });
    expect(acknowledged).toEqual(["f-1", "f-1"]);

    const transactions = await banking
      .transactions({ accountId: account.id })
      .orThrow();

    expect(transactions).toHaveLength(1);
    expect(transactions[0]?.structuredReference).toBe(OGM);

    const suggestions = await banking
      .suggestMatches(transactions[0]?.id ?? "")
      .orThrow();

    expect(suggestions[0]?.targetId).toBe(created?.id);
    expect(suggestions[0]?.reasons).toContain("reference");
  });

  it("leaves out a statement for another IBAN and stops on a file it can't read", async () => {
    const banking = createBanking({
      transport: sqlTransport(sql),
      tenant: TENANT,
    });

    const account = await banking
      .saveAccount({
        input: { name: "Savings", iban: "BE71096123456769", currency: "EUR" },
      })
      .orThrow();

    const other = await banking
      .syncDelivery({
        accountId: account.id,
        iban: "BE02001234567890",
        delivery: delivery(FILE, []),
      })
      .orThrow();

    expect(other.imported).toBe(0);

    const broken = await banking.syncDelivery({
      accountId: account.id,
      delivery: delivery("not a statement", []),
    });

    expect(!broken.ok && broken.error.hint).toBe("BANK_FILE_INVALID");
  });
});
