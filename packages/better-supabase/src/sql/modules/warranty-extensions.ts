import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { fail, SERVICE_CALLER } from "../shared.ts";
import { OPERATIONS } from "./permissions-model.ts";

const forbidden = (message: string): string =>
  fail("FORBIDDEN", message, "42501");

/**
 * B12 warranty extensions: claim line coverage decision link, approved amount,
 * and `invoice_warranty_claim` to bill the supplier.
 */
export function warrantyExtensionsSql(ctx: BlockSqlContext): string {
  const claims = ctx.table("claims");
  const tc = ctx.col("claims", "tenant");
  const lines = `${ctx.schema}.warranty_claim_lines`;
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
  select * into _row from ${claims} where id = claim;
  if not found then
    raise exception 'Warranty claim not found' using errcode = 'P0002', hint = 'NOT_FOUND';
  end if;
  if not (${SERVICE_CALLER} or ${ctx.scope.can(`_row.${tc}`, manage)}) then
    ${forbidden("not allowed to invoice warranty claims")}
  end if;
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
