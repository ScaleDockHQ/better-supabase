import type { AccountingSource } from "../accounting-sources-sql.ts";
import type { BlockSqlContext } from "../context.ts";

/**
 * What stored value books in accounting. Value that was paid for is a
 * liability, so the books carry it in `deferred_revenue`: an issue puts the
 * money received there (bank against deferred revenue), a consume or an expiry
 * moves the paid share of what left to revenue, and a refund pays it back.
 * Value granted free (a promotion, a correction) has no paid share and books
 * nothing.
 */
export function storedValueAccountingSources(
  ctx: BlockSqlContext,
): readonly AccountingSource[] {
  const movements = ctx.table("movements");
  const lots = ctx.table("lots");
  const m = (column: string): string => ctx.col("movements", column);
  const l = (column: string): string => ctx.col("lots", column);

  return [
    {
      source: "stored_value_issue",
      journal: "bank",
      fn: "accounting_stored_value_issue_lines",
      comment:
        "The entry of paid stored value for accounting: bank against the deferred revenue the value stands for.",
      body: `  select jsonb_build_object(
    'organizationId', v.${m("tenant")},
    'entryDate', v.${m("createdAt")}::date,
    'currency', x.${l("fundingCurrency")},
    'memo', 'Stored value sold', 'memoKey', 'accounting.stored_value_issue', 'memoParams', '{}'::jsonb,
    'lines', jsonb_build_array(
      jsonb_build_object('role', 'bank', 'debit', x.${l("paid")}::text),
      jsonb_build_object('role', 'deferred_revenue', 'credit', x.${l("paid")}::text))
  )
  from ${movements} v
  join ${lots} x on x.${l("id")} = v.${m("lot")}
  where v.${m("id")} = better_supabase.try_column_type(source_id, (null::${movements}).${m("id")}) and v.${m("kind")} = 'issue' and x.${l("paid")} > 0`,
    },
    {
      source: "stored_value_release",
      journal: "general",
      fn: "accounting_stored_value_release_lines",
      comment:
        "The entry of paid stored value that was used or expired: deferred revenue against revenue. A restored use runs the other way.",
      body: `  select jsonb_build_object(
    'organizationId', v.${m("tenant")},
    'entryDate', v.${m("createdAt")}::date,
    'currency', v.${m("currency")},
    'memo', 'Stored value used', 'memoKey', 'accounting.stored_value_release', 'memoParams', '{}'::jsonb,
    'lines', case when v.${m("revenueAmount")} > 0 then jsonb_build_array(
      jsonb_build_object('role', 'deferred_revenue', 'debit', v.${m("revenueAmount")}::text),
      jsonb_build_object('role', 'revenue', 'credit', v.${m("revenueAmount")}::text))
    else jsonb_build_array(
      jsonb_build_object('role', 'revenue', 'debit', (-v.${m("revenueAmount")})::text),
      jsonb_build_object('role', 'deferred_revenue', 'credit', (-v.${m("revenueAmount")})::text)) end
  )
  from ${movements} v
  where v.${m("id")} = better_supabase.try_column_type(source_id, (null::${movements}).${m("id")}) and v.${m("revenueAmount")} <> 0`,
    },
    {
      source: "stored_value_refund",
      journal: "bank",
      fn: "accounting_stored_value_refund_lines",
      comment:
        "The entry of paid stored value that was refunded: deferred revenue against bank.",
      body: `  select jsonb_build_object(
    'organizationId', v.${m("tenant")},
    'entryDate', v.${m("createdAt")}::date,
    'currency', v.${m("currency")},
    'memo', 'Stored value refunded', 'memoKey', 'accounting.stored_value_refund', 'memoParams', '{}'::jsonb,
    'lines', jsonb_build_array(
      jsonb_build_object('role', 'deferred_revenue', 'debit', v.${m("refundAmount")}::text),
      jsonb_build_object('role', 'bank', 'credit', v.${m("refundAmount")}::text))
  )
  from ${movements} v
  where v.${m("id")} = better_supabase.try_column_type(source_id, (null::${movements}).${m("id")}) and v.${m("refundAmount")} > 0`,
    },
  ];
}
