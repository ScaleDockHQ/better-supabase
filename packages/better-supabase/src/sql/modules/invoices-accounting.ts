import type { AccountingSource } from "../accounting-sources-sql.ts";
import type { BlockSqlContext } from "../context.ts";

import {
  countedLine,
  declared,
  lineAmount,
  lineColumn,
  lineDiscount,
} from "../line-items-sql.ts";
import { hasPartyCredit, partyPaymentSource } from "./invoices-collections.ts";
import { invoiceParty } from "./invoices-functions.ts";
import { invoiceCashCode } from "./invoices-ledger.ts";
import { discountSources } from "./invoices-open-items.ts";

/**
 * What invoices books in accounting: an issued invoice or credit note in the
 * sales journal (the receivable against revenue and tax per rate), each payment
 * or refund in the bank journal (bank against the receivable), each charge in
 * the sales journal (the receivable against revenue) and a written off invoice
 * in the general journal (the open balance against expenses). A purchase bill
 * books in the purchase journal: the supplier's payable against expense,
 * carrying the bill's dimensions with those of each line merged over them, and
 * deductible tax. With inventory, a product line on a bill of a purchase order
 * clears the payable its receipt booked instead of an expense, so received
 * stock isn't counted twice.
 */
export function invoiceAccountingSources(
  ctx: BlockSqlContext,
): readonly AccountingSource[] {
  const invoices = ctx.table("invoices");
  const lines = ctx.table("lines");
  const i = (column: string): string => ctx.col("invoices", column);
  const l = (column: string): string => ctx.col("lines", column);
  const ledger = ctx.of("ledger");
  const tx = (column: string): string => ledger.col("transactions", column);
  const le = (column: string): string => ledger.col("entries", column);
  const la = (column: string): string => ledger.col("accounts", column);
  const amount = lineAmount(ctx, "lines", "l");

  const discount = lineDiscount(
    ctx,
    "lines",
    "l",
    amount,
    declared(ctx, "lines", "discountBps")
      ? lineColumn(ctx, "lines", "l", "discountBps")
      : null,
  );

  const rate = lineColumn(ctx, "lines", "l", "taxRateBps");
  const code = lineColumn(ctx, "lines", "l", "taxCode");

  const purchase = ctx.has("invoices", "direction");
  const cashCode = (alias: string): string => invoiceCashCode(ctx, alias);

  const direction = (alias: string): string =>
    purchase ? `${alias}.${i("direction")} = 'purchase'` : "false";

  const party = (alias: string): string => {
    const id = (["company", "contact"] as const).find(
      (each) => invoiceParty(ctx, each) !== undefined,
    );

    return id === undefined ? "null" : `${alias}.${i(`${id}Id`)}::text`;
  };

  // Splits `total` over the rows of `scope` by `weight`; the last row takes the
  // rounding, so the rows add up to the total exactly. `w` is the running window.
  const share = (total: string, weight: string, scope = ""): string => {
    const sum = `sum(${weight}) over (${scope})`;

    return `case when coalesce(${sum}, 0) = 0
        then case when row_number() over w = count(*) over (${scope}) then ${total} else 0 end
        else round(${total} * sum(${weight}) over w / ${sum}) - round(${total} * (sum(${weight}) over w - ${weight}) / ${sum})
      end`;
  };

  // A rate's share of an invoice total: what the invoice counted at that rate.
  // Only when the counted rates don't come to the stored total, as when the app
  // keeps its own totals, the total is split over the rates in proportion.
  const rateShare = (total: string, weight: string): string =>
    `case when sum(${weight}) over () = ${total} then ${weight} else ${share(total, weight)} end`;

  const chargeTable = ctx.hasTable("charges");
  const ch = (column: string): string => ctx.col("charges", column);

  const charged = chargeTable
    ? `coalesce((select sum(y.${ch("amount")}) from ${ctx.table("charges")} y where y.${ch("invoice")} = inv.${i("id")}), 0)`
    : "0";

  const chargeSources = (): readonly AccountingSource[] =>
    chargeTable
      ? [
          {
            source: "invoice_charge",
            journal: "sales",
            fn: "accounting_invoice_charge_lines",
            comment:
              "The entry of an invoice charge for accounting: the receivable against\nrevenue, with no tax.",
            body: `  select jsonb_build_object(
    'organizationId', inv.${i("tenant")},
    'entryDate', ${ctx.has("charges", "createdAt") ? `(c.${ch("createdAt")} at time zone 'UTC')::date` : "current_date"},
    'currency', inv.${i("currency")},
    'reference', inv.${i("identifier")},
    'memo', 'Charge on ' || coalesce(inv.${i("identifier")}, inv.${i("title")}), 'memoKey', 'accounting.invoice_charge', 'memoParams', jsonb_build_object('invoice', coalesce(inv.${i("identifier")}, inv.${i("title")})),
    'lines', jsonb_build_array(
      jsonb_strip_nulls(jsonb_build_object('role', 'receivable', 'debit', c.${ch("amount")}::text, 'partyId', ${party("inv")})),
      jsonb_strip_nulls(jsonb_build_object('role', 'revenue', 'credit', c.${ch("amount")}::text, 'description', ${ctx.has("charges", "description") ? `c.${ch("description")}` : "null"})))
  )
  from ${ctx.table("charges")} c
  join ${invoices} inv on inv.${i("id")} = c.${ch("invoice")}
  where c.${ch("id")} = better_supabase.try_column_type(source_id, (null::${ctx.table("charges")}).${ch("id")}) and c.${ch("amount")} <> 0 and not (${direction("inv")})`,
          },
        ]
      : [];

  const taxLine = (
    side: string,
    amountSql: string,
    entry = "credit",
    extra = "'partyId', inv.party",
  ): string =>
    `jsonb_strip_nulls(jsonb_build_object('role', ${side}, '${entry}', (inv.sign * ${amountSql})::text, 'taxCode', s.code, 'taxRateBps', s.rate, ${extra}))`;

  // The dimensions a purchase bill line carries, merged over the bill's.
  const lineDimensions =
    purchase && ctx.has("lines", "dimensions")
      ? `case when inv.purchase then coalesce(l.${l("dimensions")}, '{}'::jsonb) else '{}'::jsonb end`
      : "'{}'::jsonb";

  // Whether a line clears the payable a stock receipt booked.
  const clearing =
    purchase && ctx.installed("inventory")
      ? `(inv.purchase and inv.ordered and ${lineColumn(ctx, "lines", "l", "productId")} is not null)`
      : "false";

  // A purchase bill splits each rate's cost over its lines' dimensions and over
  // what clears a stock receipt. A sale books one line per rate.
  const shares = purchase
    ? `  parts as (
    select ${rate} as rate, ${code}::text as code, ${clearing} as clearing, ${lineDimensions} as dim, sum(${amount} - ${discount}) as net
    from ${lines} l cross join inv
    where l.${l("parent")} = inv.id and inv.purchase and ${countedLine(ctx, "lines", "l")}
    group by 1, 2, 3, 4
  ),
  shares as (
    select r.rate, r.code, coalesce(p.clearing, false) as clearing, coalesce(p.dim, '{}'::jsonb) as dim,
      ${share("r.net", "p.net", "partition by r.rate, r.code")} as net
    from rates r left join parts p on p.rate = r.rate and p.code is not distinct from r.code
    window w as (partition by r.rate, r.code order by p.clearing, p.dim::text rows between unbounded preceding and current row)
  )`
    : `  shares as (
    select r.rate, r.code, false as clearing, '{}'::jsonb as dim, r.net from rates r
  )`;

  const salesLines = `jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('role', 'receivable', 'debit', (inv.sign * inv.total)::text, 'partyId', inv.party)))
      || coalesce((select jsonb_agg(${taxLine("'revenue'", "s.net")}) from shares s where s.net <> 0), '[]'::jsonb)
      || coalesce((select jsonb_agg(${taxLine("'tax_payable'", "s.tax")}) from rates s where s.tax <> 0), '[]'::jsonb)`;

  const purchaseLines = `jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('role', 'payable', 'credit', (inv.sign * inv.total)::text, 'partyId', inv.party)))
      || coalesce((select jsonb_agg(${taxLine("case when s.clearing then 'payable' else 'expense' end", "s.net", "debit", "'dimensions', case when not s.clearing then nullif(coalesce(inv.dimensions, '{}'::jsonb) || s.dim, '{}'::jsonb) end")}) from shares s where s.net <> 0), '[]'::jsonb)
      || coalesce((select jsonb_agg(${taxLine("'tax_receivable'", "s.tax", "debit")}) from rates s where s.tax <> 0), '[]'::jsonb)`;

  return [
    {
      source: "invoice",
      journal: "sales",
      fn: "accounting_invoice_lines",
      comment:
        "The entry of an issued invoice or credit note for accounting: the receivable\nagainst revenue and tax per rate, mirrored for a credit note. A purchase bill\ncredits the supplier's payable against expense (one line per set of line\ndimensions) and deductible tax.",
      body: `  with inv as (
    select x.${i("id")} as id, x.${i("tenant")} as tenant, x.${i("issuedOn")} as issued_on, x.${i("currency")} as currency,
      x.${i("identifier")} as identifier, x.${i("title")} as title, x.${i("subtotal")} as subtotal, x.${i("taxTotal")} as tax_total,
      x.${i("total")} as total, ${party("x")} as party,
      case when ${ctx.is("invoices", "kind", `x.${i("kind")}`, ["credit_note"])} then -1 else 1 end as sign${
        purchase
          ? `,
      ${direction("x")} as purchase, ${ctx.has("invoices", "dimensions") ? `nullif(x.${i("dimensions")}, '{}'::jsonb)` : "null::jsonb"} as dimensions,
      ${ctx.installed("inventory") && ctx.has("invoices", "purchaseOrder") ? `x.${i("purchaseOrder")} is not null` : "false"} as ordered`
          : ""
      }
    from ${invoices} x
    where x.${i("id")} = better_supabase.try_column_type(source_id, (null::${invoices}).${i("id")}) and ${ctx.is("invoices", "status", `x.${i("status")}`, ["draft", "void"], true)}
  ),
  counted as (
    select (g.value ->> 'rate')::integer as rate, g.value ->> 'code' as code, (g.value ->> 'net')::bigint as net, (g.value ->> 'tax')::bigint as tax
    from inv cross join lateral jsonb_array_elements(${ctx.fn("invoice_totals_by_rate")}(inv.id) -> 'groups') g
  ),
  rates as (
    select g.rate, g.code,
      ${rateShare("inv.subtotal", "g.net")} as net,
      ${rateShare("inv.tax_total", "g.tax")} as tax
    from counted g cross join inv
    window w as (order by g.rate, g.code nulls first rows between unbounded preceding and current row)
  ),
${shares}
  select jsonb_build_object(
    'organizationId', inv.tenant,
    'entryDate', inv.issued_on,
    'currency', inv.currency,
    'reference', inv.identifier,
    'memo', inv.title,
    'lines', ${purchase ? `case when inv.purchase then ${purchaseLines} else ${salesLines} end` : salesLines}
  )${purchase ? " || case when inv.purchase then jsonb_build_object('journal', 'purchase') else '{}'::jsonb end" : ""}
  from inv`,
    },
    {
      source: "invoice_payment",
      journal: "bank",
      fn: "accounting_invoice_payment_lines",
      comment:
        "The entry of an invoice payment for accounting: bank against the receivable,\nthe other way round for a refund. Paying a purchase bill debits the payable\nand credits bank.",
      body: `  select jsonb_build_object(
    'organizationId', inv.${i("tenant")},
    'entryDate', (y.${tx("effectiveAt")} at time zone 'UTC')::date,
    'currency', inv.${i("currency")},
    'reference', coalesce(y.${tx("metadata")} ->> 'reference', inv.${i("identifier")}),
    'memo', 'Payment of ' || coalesce(inv.${i("identifier")}, inv.${i("title")}), 'memoKey', 'accounting.invoice_payment', 'memoParams', jsonb_build_object('invoice', coalesce(inv.${i("identifier")}, inv.${i("title")})),
    'lines', jsonb_build_array(
      jsonb_build_object('role', 'bank', ${purchase ? `case when ${direction("inv")} then 'credit' else 'debit' end` : "'debit'"}, p.amount::text),
      jsonb_strip_nulls(jsonb_build_object('role', ${purchase ? `case when ${direction("inv")} then 'payable' else 'receivable' end` : "'receivable'"}, ${purchase ? `case when ${direction("inv")} then 'debit' else 'credit' end` : "'credit'"}, p.amount::text, 'partyId', ${party("inv")}, 'settles', jsonb_build_object('sourceType', 'invoice', 'sourceId', inv.${i("id")}::text))))
  )
  from ${ledger.table("transactions")} y
  join ${invoices} inv on inv.${i("id")} = (y.${tx("metadata")} ->> 'invoiceId')::uuid
  cross join lateral (
    select sum(e.${le("amount")}) as amount from ${ledger.table("entries")} e
    join ${ledger.table("accounts")} a on a.${la("id")} = e.${le("account")}
    where e.${le("transaction")} = y.${tx("id")} and a.${la("code")} = ${cashCode("inv")}
  ) p
  where y.${tx("id")} = better_supabase.try_column_type(source_id, (null::${ledger.table("transactions")}).${tx("id")}) and y.${tx("referenceType")} = 'invoices' and p.amount <> 0`,
    },
    ...chargeSources(),
    ...discountSources(ctx, party),
    {
      source: "invoice_write_off",
      journal: "general",
      fn: "accounting_invoice_write_off_lines",
      comment:
        "The entry of a written-off invoice for accounting: the open balance against\nexpenses, the receivable cleared.",
      body: `  select jsonb_build_object(
    'organizationId', inv.${i("tenant")},
    'currency', inv.${i("currency")},
    'reference', inv.${i("identifier")},
    'memo', 'Write-off of ' || coalesce(inv.${i("identifier")}, inv.${i("title")}), 'memoKey', 'accounting.invoice_write_off', 'memoParams', jsonb_build_object('invoice', coalesce(inv.${i("identifier")}, inv.${i("title")})),
    'lines', jsonb_build_array(
      jsonb_build_object('role', 'expense', 'debit', b.balance::text),
      jsonb_strip_nulls(jsonb_build_object('role', 'receivable', 'credit', b.balance::text, 'partyId', ${party("inv")})))
  )
  from ${invoices} inv
  cross join lateral (select inv.${i("total")} + ${charged} - inv.${i("creditedTotal")} - inv.${i("paidTotal")} as balance) b
  where inv.${i("id")} = better_supabase.try_column_type(source_id, (null::${invoices}).${i("id")}) and b.balance > 0 and not (${direction("inv")})`,
    },
    ...partyPaymentSource(ctx),
    paymentReversalSource(ctx),
  ];
}

/**
 * The accounting source of a reversed invoice payment, keyed by the reversal's
 * ledger transaction: the entry of the payment it reverses (an
 * `invoice_payment`, or an `invoice_credit_application` for credit) with debit
 * and credit swapped, dated on the reversal and linked to that entry through
 * `reverses`. It comes last, because its body calls the other lines functions.
 */
function paymentReversalSource(ctx: BlockSqlContext): AccountingSource {
  const invoices = ctx.table("invoices");
  const i = (column: string): string => ctx.col("invoices", column);
  const ledger = ctx.of("ledger");
  const transactions = ledger.table("transactions");
  const tx = (column: string): string => ledger.col("transactions", column);
  const credit = hasPartyCredit(ctx);
  const label = `coalesce(inv.${i("identifier")}, inv.${i("title")})`;

  const original = credit
    ? `case when y.${tx("metadata")} ->> 'method' = 'credit' then 'invoice_credit_application' else 'invoice_payment' end`
    : "'invoice_payment'";

  const doc = credit
    ? `case s.source_type when 'invoice_credit_application' then ${ctx.fn("accounting_invoice_credit_application_lines")}(y.${tx("reverses")}::text)
      else ${ctx.fn("accounting_invoice_payment_lines")}(y.${tx("reverses")}::text) end`
    : `${ctx.fn("accounting_invoice_payment_lines")}(y.${tx("reverses")}::text)`;

  return {
    source: "invoice_payment_reversal",
    journal: "bank",
    fn: "accounting_invoice_payment_reversal_lines",
    comment:
      "The entry of a reversed invoice payment for accounting: the entry of the\npayment it reverses with debit and credit swapped, linked to it.",
    body: `  select (o.doc - 'lines') || jsonb_build_object(
    'entryDate', (y.${tx("effectiveAt")} at time zone 'UTC')::date,
    'memo', 'Reversal of payment of ' || ${label}, 'memoKey', 'accounting.invoice_payment_reversal', 'memoParams', jsonb_build_object('invoice', ${label}),
    'reverses', jsonb_build_object('sourceType', s.source_type, 'sourceId', y.${tx("reverses")}::text),
    'lines', (select jsonb_agg((l.value - 'debit' - 'credit') || jsonb_strip_nulls(jsonb_build_object('debit', l.value -> 'credit', 'credit', l.value -> 'debit'))
      order by l.ordinality) from jsonb_array_elements(o.doc -> 'lines') with ordinality l))
  from ${transactions} y
  join ${invoices} inv on inv.${i("id")} = (y.${tx("metadata")} ->> 'invoiceId')::uuid
  cross join lateral (select ${original} as source_type) s
  cross join lateral (select ${doc} as doc) o
  where y.${tx("id")} = better_supabase.try_column_type(source_id, (null::${transactions}).${tx("id")}) and y.${tx("referenceType")} = 'invoices'
    and y.${tx("reverses")} is not null and o.doc is not null`,
  };
}
