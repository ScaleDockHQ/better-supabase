import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks as render } from "../../../src/sql/render.ts";

const TENANT = "33333333-3333-4333-8333-333333333333";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const ALLOW = `
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);`;

const LAYOUT: Parameters<typeof render>[1] = {
  modules: {
    invoices: {
      columns: {
        invoices: {
          discountBps: "discount_bps",
          discountAmount: "discount_amount",
        },
        lines: { fixedTax: "fixed_tax" },
      },
    },
  },
};

interface Line {
  readonly unitAmount: string;
  readonly taxRateBps?: number;
  readonly taxCode?: string;
  readonly quantity?: number;
  readonly discountBps?: number;
  readonly discountAmount?: string;
  readonly fixedTax?: string;
  readonly dimensions?: Readonly<Record<string, string>>;
}

/** What an entry books per role and rate, less the receivable or payable. */
type Booked = Readonly<Record<string, number>>;

let connection: PgliteConnection | undefined;

async function rows<Row>(sql: string): Promise<readonly Row[]> {
  const result = await connection?.driver.query(sql);

  // SAFETY: each caller names the columns its own query selects.
  return (result?.rows ?? []) as Row[];
}

/** Runs PL/pgSQL that ends with the invoice it made in `v_id`, and returns it. */
async function invoiceFrom(body: string): Promise<string> {
  await connection?.driver.exec(`do $do$
declare
  v_id uuid;
begin
  ${SERVICE}
  ${body}
  perform set_config('test.invoice', v_id::text, false);
end;
$do$;`);

  const [row] = await rows<{ readonly id: string }>(
    "select current_setting('test.invoice') as id",
  );

  return row?.id ?? "";
}

/** Issues an invoice and returns its id. `after` runs on the issued row. */
function issue(
  header: Readonly<Record<string, unknown>>,
  lines: readonly Line[],
  after = "",
): Promise<string> {
  return invoiceFrom(`v_id := (better_supabase.create_invoice('${TENANT}',
    $j$${JSON.stringify({ title: "Work", currency: "EUR", ...header })}$j$::jsonb,
    $j$${JSON.stringify(lines.map((line, n) => ({ description: `Line ${n + 1}`, ...line })))}$j$::jsonb) ->> 'id')::uuid;
  perform better_supabase.issue_invoice(v_id, '2026-03-02');
  ${after}`);
}

/** The entry the block builds for invoice `id`, summed per role and rate. */
async function booked(id: string): Promise<Booked> {
  const found = await rows<{ readonly key: string; readonly amount: number }>(`
    select (l.value ->> 'role') || coalesce('@' || (l.value ->> 'taxRateBps'), '') as key,
      sum(coalesce((l.value ->> 'debit')::bigint, 0) - coalesce((l.value ->> 'credit')::bigint, 0))::int as amount
    from jsonb_array_elements(better_supabase.accounting_invoice_lines('${id}') -> 'lines') l
    group by 1 order by 1`);

  return Object.fromEntries(found.map(({ key, amount }) => [key, amount]));
}

/** What the invoice's tax block stored per rate, as a sales entry books it. */
async function taxLines(id: string): Promise<Booked> {
  const found = await rows<{
    readonly rate: number;
    readonly net: number;
    readonly tax: number;
  }>(`
    select tax_rate_bps as rate, sum(net)::int as net, sum(tax)::int as tax
    from better_supabase.invoice_tax_lines where invoice_id = '${id}' group by 1`);

  return Object.fromEntries(
    found
      .flatMap(({ rate, net, tax }): [string, number][] => [
        [`revenue@${rate}`, -net],
        [`tax_payable@${rate}`, -tax],
      ])
      .filter(([, amount]) => amount !== 0),
  );
}

const sum = (entry: Booked): number =>
  Object.values(entry).reduce((total, amount) => total + amount, 0);

describe("invoice entries per tax rate", { timeout: 60_000 }, () => {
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

    const files = render(
      [
        "organizations",
        "outbox",
        "audit",
        "subjects",
        "ledger",
        "tax",
        "accounting",
        "invoices",
      ],
      LAYOUT,
    );

    await migrateLite(connection, [
      ROLES,
      ...files.filter((file) => file.kind === "schema").map((f) => f.contents),
    ]);

    for (const file of files.filter((each) => each.kind === "data")) {
      await connection.driver.exec(file.contents);
    }

    await connection.driver.exec(ALLOW);
  }, 120_000);

  afterAll(async () => {
    await connection?.close();
  });

  it("takes a fixed line discount off the rate of its own line", async () => {
    const id = await issue({}, [
      { unitAmount: "10000", taxRateBps: 2100, discountAmount: "5000" },
      { unitAmount: "10000", taxRateBps: 900 },
    ]);

    await expect(booked(id)).resolves.toEqual({
      receivable: 16_950,
      "revenue@2100": -5000,
      "revenue@900": -10_000,
      "tax_payable@2100": -1050,
      "tax_payable@900": -900,
    });
  });

  it("books net revenue per rate when prices include tax", async () => {
    const id = await issue({ pricesIncludeTax: true }, [
      { unitAmount: "12100", taxRateBps: 2100 },
      { unitAmount: "10900", taxRateBps: 900 },
    ]);

    await expect(booked(id)).resolves.toEqual({
      receivable: 23_000,
      "revenue@2100": -10_000,
      "revenue@900": -10_000,
      "tax_payable@2100": -2100,
      "tax_payable@900": -900,
    });
  });

  it("spreads a discount on the whole invoice over the rates", async () => {
    const id = await issue({ discountAmount: "3000" }, [
      { unitAmount: "20000", taxRateBps: 2100 },
      { unitAmount: "10000", taxRateBps: 900 },
    ]);

    await expect(booked(id)).resolves.toEqual({
      receivable: 31_590,
      "revenue@2100": -18_000,
      "revenue@900": -9000,
      "tax_payable@2100": -3780,
      "tax_payable@900": -810,
    });
  });

  it("keeps two rates apart that cancel each other out", async () => {
    const id = await issue({}, [
      { unitAmount: "10000", taxRateBps: 2100 },
      { unitAmount: "-10000", taxRateBps: 900 },
    ]);

    await expect(booked(id)).resolves.toEqual({
      receivable: 1200,
      "revenue@2100": -10_000,
      "revenue@900": 10_000,
      "tax_payable@2100": -2100,
      "tax_payable@900": 900,
    });
  });

  it("books a purchase bill's fixed tax and splits its cost over the lines' dimensions", async () => {
    const id = await issue({ direction: "purchase", supplierReference: "S1" }, [
      {
        unitAmount: "10000",
        taxRateBps: 2100,
        discountAmount: "4000",
        dimensions: { project: "a" },
      },
      { unitAmount: "2000", taxRateBps: 2100, dimensions: { project: "b" } },
      { unitAmount: "5000", taxRateBps: 900, fixedTax: "451" },
    ]);

    await expect(booked(id)).resolves.toEqual({
      payable: -15_131,
      "expense@2100": 8000,
      "expense@900": 5000,
      "tax_receivable@2100": 1680,
      "tax_receivable@900": 451,
    });
    await expect(
      rows(`select l.value -> 'dimensions' ->> 'project' as project, l.value ->> 'debit' as debit
        from jsonb_array_elements(better_supabase.accounting_invoice_lines('${id}') -> 'lines') l
        where l.value ->> 'role' = 'expense' order by 1 nulls last`),
    ).resolves.toEqual([
      { project: "a", debit: "6000" },
      { project: "b", debit: "2000" },
      { project: null, debit: "5000" },
    ]);
  });

  it("splits totals the app stored itself in proportion to the counted rates", async () => {
    const id = await issue(
      {},
      [
        { unitAmount: "10000", taxRateBps: 2100, discountAmount: "5000" },
        { unitAmount: "10000", taxRateBps: 900 },
      ],
      `set local session_replication_role = replica;
  update better_supabase.invoices set subtotal = 13500, tax_total = 1755, total = 15255 where id = v_id;
  set local session_replication_role = origin;`,
    );

    await expect(booked(id)).resolves.toEqual({
      receivable: 15_255,
      "revenue@2100": -4500,
      "revenue@900": -9000,
      "tax_payable@2100": -945,
      "tax_payable@900": -810,
    });
  });

  it("mirrors a credit note", async () => {
    const id = await issue({}, [
      { unitAmount: "10000", taxRateBps: 2100, discountAmount: "5000" },
      { unitAmount: "10000", taxRateBps: 900 },
    ]);

    const invoice = await booked(id);

    const credit = await booked(
      await invoiceFrom(`v_id := (better_supabase.credit_invoice('${id}', null, 'returned') ->> 'id')::uuid;
  perform better_supabase.issue_invoice(v_id, '2026-03-03');`),
    );

    expect(credit).toEqual(
      Object.fromEntries(
        Object.entries(invoice).map(([key, amount]) => [key, -amount]),
      ),
    );
  });

  it("books what the tax lines say, for any mix of rates, codes and discounts", async () => {
    // A seeded generator, so a failure repeats.
    let seed = 20_260_302;

    const pick = (below: number): number => {
      seed = (seed * 48_271) % 2_147_483_647;

      return seed % below;
    };

    for (let round = 0; round < 60; round += 1) {
      const lines = Array.from({ length: 1 + pick(5) }, (): Line => ({
        quantity: 1 + pick(400) / 100,
        unitAmount: String(1 + pick(20_000)),
        taxRateBps: [0, 900, 2100][pick(3)] ?? 0,
        ...(pick(2) === 0 ? { discountBps: pick(5000) } : {}),
        ...(pick(2) === 0 ? { discountAmount: String(pick(3000)) } : {}),
      }));

      const header = {
        pricesIncludeTax: pick(2) === 0,
        ...(pick(3) === 0 ? { discountBps: pick(3000) } : {}),
      };

      const id = await issue(header, lines);
      const { receivable = 0, ...entry } = await booked(id);

      // The header and lines are part of the comparison, so a failure names them.
      expect({ header, lines, entry }).toEqual({
        header,
        lines,
        entry: await taxLines(id),
      });
      expect(receivable + sum(entry)).toBe(0);
    }
  });

  it("books the tax of a code without an account to the tax role, and reports it as tax", async () => {
    const tenant = "33333333-3333-4333-8333-333333333334";

    await connection?.driver.exec(`do $do$
declare
  v_id uuid;
begin
  ${SERVICE}
  perform better_supabase.setup_accounting('${tenant}', 'EUR', null);
  perform better_supabase.open_fiscal_year('${tenant}', 2026);
  perform better_supabase.upsert_tax_code('${tenant}', '{"code":"VAT21","name":"VAT 21%","type":"sales","rateBps":2100,"returnBoxes":["1a"]}'::jsonb);
  perform better_supabase.upsert_tax_code('${tenant}', '{"code":"IN21","name":"Input VAT 21%","type":"purchase","rateBps":2100,"returnBoxes":["5b"]}'::jsonb);
  v_id := (better_supabase.create_invoice('${tenant}', '{"title":"Work","currency":"EUR"}'::jsonb,
    '[{"description":"Work","unitAmount":"10000","taxRateBps":2100}]'::jsonb) ->> 'id')::uuid;
  perform better_supabase.issue_invoice(v_id, '2026-03-02');
  v_id := (better_supabase.create_invoice('${tenant}', '{"title":"Parts","currency":"EUR","direction":"purchase","supplierReference":"S1"}'::jsonb,
    '[{"description":"Parts","unitAmount":"4000","taxRateBps":2100}]'::jsonb) ->> 'id')::uuid;
  perform better_supabase.issue_invoice(v_id, '2026-03-02');
end;
$do$;`);

    await expect(
      rows(`select a.code, sum(l.credit - l.debit)::int as net
        from better_supabase.accounting_entry_lines l join better_supabase.accounting_accounts a on a.id = l.account_id
        where l.tenant_id = '${tenant}' and l.tax_code_id is not null group by 1 order by 1`),
    ).resolves.toEqual([
      { code: "1400", net: -840 },
      { code: "2100", net: 2100 },
      { code: "4000", net: 10_000 },
      { code: "6000", net: -4000 },
    ]);
    await expect(
      rows(`select r -> 'boxes' as boxes, r ->> 'netTax' as net_tax
        from better_supabase.accounting_tax_report('${tenant}', '2026-03-01', '2026-03-31') r`),
    ).resolves.toEqual([
      {
        boxes: [
          { box: "1a", base: "10000", tax: "2100" },
          { box: "5b", base: "4000", tax: "840" },
        ],
        net_tax: "1260",
      },
    ]);
  });
});
