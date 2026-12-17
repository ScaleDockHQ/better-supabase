import * as fc from "fast-check";
import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";
import type { LiteLayout } from "../../support/lite-layouts.ts";

import { assertAsyncProperty } from "../../fixtures/property.ts";
import { liteLayouts } from "../../support/lite-layouts.ts";
import { renderBlocks } from "../app-columns.ts";

// The deposit deductions of a final invoice are the deposit's own breakdown
// per tax rate, as the block counts its totals: VAT once per rate, the
// document discount spread over the rates, no VAT at rate 0, and a fixed line
// discount on a credit line as on any other line.

const TENANT = "11111111-1111-4111-8111-111111111111";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const PGCRYPTO = `
create schema if not exists extensions;
create or replace function extensions.gen_random_bytes(n integer) returns bytea
language sql volatile as $$
  select decode(substr(repeat(md5(random()::text), 8), 1, n * 2), 'hex')
$$;
create or replace function extensions.digest(data text, kind text) returns bytea
language sql immutable as $$
  select sha256(convert_to(data, 'UTF8'))
$$;
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

const BOOT = { timeout: 120_000 };

const NAMES = ["quotes", "invoices"] as const;

const HEADER = {
  discountBps: "discount_bps",
  discountAmount: "discount_amount",
};

// Without a fixed tax column: the deduction is a net or gross amount per rate.
const PLAIN: AnyBlocksConfig = { invoices: { columns: { invoices: HEADER } } };

// With one: the deduction keeps the deposit's tax per rate.
const FIXED: AnyBlocksConfig = {
  invoices: { columns: { invoices: HEADER, lines: { fixedTax: "fixed_tax" } } },
};

// The app keeps the totals.
const APP: AnyBlocksConfig = {
  invoices: {
    columns: { invoices: HEADER, lines: { fixedTax: "fixed_tax" } },
    options: { totals: "app" },
  },
};

const layoutOf = (
  modules: AnyBlocksConfig,
  names: readonly string[] = NAMES,
): LiteLayout => {
  const files = renderBlocks(names, { modules });

  return {
    migrations: [
      ROLES,
      PGCRYPTO,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    ],
    seed: files
      .filter((file) => file.kind === "data")
      .map((file) => file.contents),
  };
};

const WITH_TAX = [...NAMES, "tax"];

const db = liteLayouts([
  layoutOf(PLAIN),
  layoutOf(FIXED),
  layoutOf(APP),
  layoutOf(FIXED, WITH_TAX),
]);

const run = (
  check: string,
  modules: AnyBlocksConfig,
  names: readonly string[] = NAMES,
): Promise<void> => db.run(layoutOf(modules, names), check);

// An accepted quote with a large line at every rate the deposits use, so no
// deduction takes a rate below zero.
const QUOTE = `v_quote := (better_supabase.create_quote('${TENANT}', '{"title": "Work", "currency": "EUR"}'::jsonb,
    '[{"description": "A", "unitAmount": "100000000", "taxRateBps": 0},
      {"description": "B", "unitAmount": "100000000", "taxRateBps": 900},
      {"description": "C", "unitAmount": "100000000", "taxRateBps": 1000},
      {"description": "D", "unitAmount": "100000000", "taxRateBps": 2100}]'::jsonb) ->> 'id')::uuid;
  perform better_supabase.send_quote(v_quote);
  perform better_supabase.decide_quote(v_quote, 'accepted', null, 'Ann');`;

/** A draft deposit invoice of the quote with `header` attributes and `lines`. */
const deposit = (header: string, lines: string): string =>
  `v_deposit := (better_supabase.create_invoice('${TENANT}',
    jsonb_build_object('title', 'Deposit', 'currency', 'EUR', 'depositBps', 1000,
      'origin', jsonb_build_object('type', 'quote', 'id', v_quote::text)) || ${header}::jsonb,
    ${lines}::jsonb) ->> 'id')::uuid;`;

// The final invoice's deduction lines as [rate, unit amount, fixed tax].
const DEDUCTED = `v_final := better_supabase.invoice_from_quote(v_quote, null);
  select coalesce(jsonb_agg(jsonb_build_array(l.tax_rate_bps, l.unit_amount, {fixed}) order by l.tax_rate_bps), '[]'::jsonb) into v_rows
  from better_supabase.invoice_lines l where l.parent_id = (v_final ->> 'id')::uuid and l.description like 'Deposit %';`;

const deducted = (fixed: boolean): string =>
  DEDUCTED.replace("{fixed}", fixed ? "l.fixed_tax" : "null");

const expectRows = (rows: string): string => `if v_rows <> '${rows}'::jsonb then
    raise exception 'deductions % (want ${rows}), deposit %', v_rows,
      (select jsonb_build_object('subtotal', subtotal, 'tax', tax_total, 'total', total) from better_supabase.invoices where id = v_deposit);
  end if;`;

const DECLARE = `declare
  v_quote uuid;
  v_deposit uuid;
  v_final jsonb;
  v_rows jsonb;`;

/** One check: an issued deposit with `lines`, then the final invoice. */
const check = (
  header: string,
  lines: string,
  rows: string,
  fixed: boolean,
  before = "",
): string => `do $$
${DECLARE}
begin
  ${SERVICE}
  ${QUOTE}
  ${deposit(header, lines)}${before}
  perform better_supabase.issue_invoice(v_deposit, current_date);
  ${deducted(fixed)}
  ${expectRows(rows)}
end;
$$;`;

const NO_HEADER = "'{}'";

describe("deposit deductions follow the deposit's own breakdown", BOOT, () => {
  it("counts VAT once per rate, not per line", async () => {
    const lines = `'[{"description": "A", "unitAmount": "5", "taxRateBps": 1000},
      {"description": "B", "unitAmount": "5", "taxRateBps": 1000},
      {"description": "C", "unitAmount": "5", "taxRateBps": 1000}]'`;

    await expect(
      run(check(NO_HEADER, lines, "[[1000, -15, -2]]", true), FIXED),
    ).resolves.toBeUndefined();
    await expect(
      run(check(NO_HEADER, lines, "[[1000, -15, -2]]", true), FIXED, WITH_TAX),
    ).resolves.toBeUndefined();
  });

  it("writes the deposit's totals with VAT once per rate", async () => {
    await expect(
      run(
        `do $$
${DECLARE}
begin
  ${SERVICE}
  ${QUOTE}
  ${deposit(NO_HEADER, `'[{"description": "A", "unitAmount": "5", "taxRateBps": 1000}, {"description": "B", "unitAmount": "5", "taxRateBps": 1000}, {"description": "C", "unitAmount": "5", "taxRateBps": 1000}]'`)}
  if (select jsonb_build_array(subtotal, tax_total, total) from better_supabase.invoices where id = v_deposit) <> '[15, 2, 17]'::jsonb then
    raise exception 'totals %', (select jsonb_build_array(subtotal, tax_total, total) from better_supabase.invoices where id = v_deposit);
  end if;
end;
$$;`,
        PLAIN,
      ),
    ).resolves.toBeUndefined();
  });

  it("takes the deposit's document discount off its deduction", async () => {
    const lines = `'[{"description": "A", "unitAmount": "1000", "taxRateBps": 2100}]'`;

    await expect(
      run(
        check(`'{"discountBps": 1000}'`, lines, "[[2100, -900, -189]]", true),
        FIXED,
      ),
    ).resolves.toBeUndefined();
    await expect(
      run(
        check(`'{"discountBps": 1000}'`, lines, "[[2100, -900, null]]", false),
        PLAIN,
      ),
    ).resolves.toBeUndefined();
  });

  it("charges no VAT at rate 0, even with a fixed tax on the line", async () => {
    await expect(
      run(
        check(
          NO_HEADER,
          `'[{"description": "A", "unitAmount": "1000", "taxRateBps": 0, "fixedTax": "50"}]'`,
          "[[0, -1000, 0]]",
          true,
        ),
        FIXED,
      ),
    ).resolves.toBeUndefined();
  });

  it("takes a fixed line discount off a credit line too", async () => {
    await expect(
      run(
        check(
          NO_HEADER,
          `'[{"description": "A", "unitAmount": "2000", "taxRateBps": 2100},
            {"description": "B", "unitAmount": "-500", "discountAmount": "100", "taxRateBps": 2100}]'`,
          "[[2100, -1600, -336]]",
          true,
        ),
        FIXED,
      ),
    ).resolves.toBeUndefined();
  });

  it("rounds a percentage line discount as an amount of its own", async () => {
    // 10% of 5 is 0.5, an allowance of 1 (EN 16931 BT-136), so the line is 4.
    await expect(
      run(
        check(
          NO_HEADER,
          `'[{"description": "A", "unitAmount": "5", "discountBps": 1000, "taxRateBps": 0}]'`,
          "[[0, -4, 0]]",
          true,
        ),
        FIXED,
      ),
    ).resolves.toBeUndefined();
  });

  it("with the app's totals, deducts what the deposit's stored totals charged", async () => {
    // A VAT regime the block doesn't know zeroes the deposit's tax.
    await expect(
      run(
        check(
          NO_HEADER,
          `'[{"description": "A", "unitAmount": "1000", "taxRateBps": 2100},
            {"description": "B", "unitAmount": "1000", "taxRateBps": 900}]'`,
          "[[900, -1000, 0], [2100, -1000, 0]]",
          true,
          `
  update better_supabase.invoices set subtotal = 2000, tax_total = 0, total = 2000 where id = v_deposit;`,
        ),
        APP,
      ),
    ).resolves.toBeUndefined();
  });
});

/** A line of a generated deposit. */
interface Line {
  readonly quantity: number;
  readonly unit: number;
  readonly bps: number;
  readonly off: number;
  readonly rate: number;
}

const line: fc.Arbitrary<Line> = fc.record({
  quantity: fc.constantFrom(1, 2, 3, 1.5),
  unit: fc.integer({ min: -2000, max: 20_000 }),
  bps: fc.constantFrom(0, 0, 1000, 333, 5000),
  off: fc.constantFrom(0, 0, 1, 99, 250),
  rate: fc.constantFrom(0, 900, 1000, 2100),
});

const roundHalfAway = (value: number): number =>
  Math.sign(value) * Math.round(Math.abs(value));

/** A line's net, as the block counts it. */
const netOf = (each: Line): number => {
  const amount = roundHalfAway(each.quantity * each.unit);
  const share = roundHalfAway((amount * each.bps) / 10_000);
  const rest = amount - share;

  return rest - Math.sign(rest) * Math.min(Math.abs(rest), each.off);
};

/** The net and VAT per rate of `lines`: VAT once per rate on its net. */
const breakdown = (lines: readonly Line[]): [number, number, number][] => {
  const nets = new Map<number, number>();

  for (const each of lines) {
    nets.set(each.rate, (nets.get(each.rate) ?? 0) + netOf(each));
  }

  return [...nets.entries()]
    .toSorted(([left], [right]) => left - right)
    .map(([rate, net]): [number, number, number] => [
      rate,
      net,
      roundHalfAway((net * rate) / 10_000),
    ])
    .filter(([, net, tax]) => net !== 0 || tax !== 0);
};

// The lines as the deposit's JSON and the deduction rows the model expects.
const caseOf = (lines: readonly Line[]): [string, string] => [
  JSON.stringify(
    lines.map((each) => ({
      description: "Line",
      quantity: each.quantity,
      unitAmount: String(each.unit),
      discountBps: each.bps,
      discountAmount: String(each.off),
      taxRateBps: each.rate,
    })),
  ),
  JSON.stringify(
    breakdown(lines).map(([rate, net, tax]) => [rate, -net, -tax]),
  ),
];

const deducts = async (lines: readonly Line[]): Promise<void> => {
  const [json, rows] = caseOf(lines);

  await run(check(NO_HEADER, `'${json}'`, rows, true), FIXED);
};

// Two properties of 15 runs each, so neither passes the unit time limit: one
// for VAT and percentage discounts on several lines a rate, one for fixed
// discounts on credit lines.
describe("deposit deductions, property", BOOT, () => {
  it("deducts each rate's net and VAT, counted once per rate", async () => {
    const charged = fc.record({
      quantity: fc.constantFrom(1, 2, 3, 1.5),
      unit: fc.integer({ min: 1, max: 20_000 }),
      bps: fc.constantFrom(0, 1000, 333, 5000),
      off: fc.constant(0),
      rate: fc.constantFrom(0, 900, 2100),
    });

    await assertAsyncProperty(
      fc.asyncProperty(
        fc.array(charged, { minLength: 2, maxLength: 6 }),
        deducts,
      ),
      { numRuns: 15 },
    );
  });

  it("takes a fixed discount off each line in its own sign", async () => {
    const credit = fc.record({
      quantity: fc.constantFrom(1, 2, 1.5),
      unit: fc.integer({ min: -2000, max: -1 }),
      bps: fc.constantFrom(0, 1000),
      off: fc.constantFrom(1, 99, 250),
      rate: fc.constantFrom(0, 1000, 2100),
    });

    await assertAsyncProperty(
      fc.asyncProperty(
        fc.tuple(credit, fc.array(line, { maxLength: 4 })),
        ([first, rest]) => deducts([first, ...rest]),
      ),
      { numRuns: 15 },
    );
  });
});
