import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { loadRecord, recordGuard } from "../record-guard.ts";
import { fail, SERVICE_CALLER } from "../shared.ts";
import { OPERATIONS } from "./permissions-model.ts";

const forbidden = (message: string): string =>
  fail("WARRANTY_FORBIDDEN", message, "42501");

/**
 * B12 warranty extensions: claim line coverage decision link, approved amount,
 * and `invoice_warranty_claim` to bill the supplier.
 */
export function warrantyExtensionsSql(ctx: BlockSqlContext): string {
  const claims = ctx.table("claims");
  const tc = ctx.col("claims", "tenant");
  const lines = ctx.table("lines");
  const manage = ctx.permission("write", OPERATIONS["warranty.write"]);

  return `
-- B12: warranty claim lines approved amount, coverage decision link, invoice_warranty_claim
alter table ${lines}
  add column if not exists approved_amount numeric,
  add column if not exists coverage_decision_id uuid,
  add column if not exists source_type text,
  add column if not exists source_id uuid;

alter table ${claims}
  add column if not exists supplier_invoice_id uuid;

create or replace function ${ctx.fn("invoice_warranty_claim")}(
  claim uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  _row ${claims}%rowtype;
  _approved numeric;
begin
  ${loadRecord(
    `select * into _row from ${claims} where id = claim;`,
    fail("WARRANTY_NOT_FOUND", "Warranty claim not found", "P0002"),
    recordGuard({
      scope: ctx.scope,
      tenant: `_row.${tc}`,
      read: ctx.permission("read", OPERATIONS["warranty.read"]),
      write: manage,
      missing: fail("WARRANTY_NOT_FOUND", "Warranty claim not found", "P0002"),
      forbidden: forbidden("not allowed to invoice warranty claims"),
      service: SERVICE_CALLER,
    }),
  )}
  select coalesce(sum(coalesce(approved_amount, amount, 0)), 0) into _approved
  from ${lines}
  where claim_id = claim;
  return jsonb_build_object(
    'claimId', claim,
    'approvedAmount', _approved,
    'supplierInvoiceId', _row.supplier_invoice_id
  );
end;
$$;
`;
}

export function warrantyExtensionsContract(): readonly BlockSqlContractFunction[] {
  return [{ name: "invoice_warranty_claim", args: ["uuid"], returns: "jsonb" }];
}
