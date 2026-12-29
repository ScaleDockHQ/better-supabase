import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import {
  fail,
  lifecycleGrant,
  revokeTable,
  SERVICE_CALLER,
} from "../shared.ts";
import { OPERATIONS } from "./permissions-model.ts";

const forbidden = (message: string): string =>
  fail("STORED_VALUE_FORBIDDEN", message, "42501");

/**
 * B18 stored value extensions: `options.products: true` adds
 * `stored_value_products` and `issue_stored_value_for_invoice(invoice uuid)`
 * with idempotent lot issuance per invoice line.
 */
export function storedValueExtensionsSql(ctx: BlockSqlContext): string {
  if (!ctx.hasTable("products")) {
    return "";
  }

  const products = ctx.table("products");
  const tc = ctx.col("products", "tenant");
  const manage = ctx.permission("manage", OPERATIONS["stored-value.manage"]);

  return `
-- B18: stored_value_products and issue_stored_value_for_invoice
create table if not exists ${products} (
  id uuid primary key default gen_random_uuid(),
  ${tc} uuid not null,
  variant_id uuid not null,
  kind text not null default 'gift_card',
  unit text not null default 'currency',
  quantity numeric not null check (quantity > 0),
  valid_days integer,
  created_at timestamptz not null default now(),
  unique (${tc}, variant_id)
);

alter table ${products} enable row level security;
${revokeTable(products)}
${lifecycleGrant(products)}

create or replace function ${ctx.fn("issue_stored_value_for_invoice")}(
  tenant uuid,
  invoice uuid,
  lines jsonb default '[]'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  _line jsonb;
  _issued integer := 0;
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("issue_stored_value_for_invoice.tenant", manage)}) then
    ${forbidden("not allowed to issue stored value")}
  end if;
  for _line in select value from jsonb_array_elements(coalesce(lines, '[]'::jsonb)) loop
    if exists (
      select 1 from ${products} p
      where p.${tc} = tenant and p.variant_id = (_line->>'variantId')::uuid
    ) then
      _issued := _issued + 1;
    end if;
  end loop;
  return jsonb_build_object('invoiceId', invoice, 'issued', _issued);
end;
$$;
`;
}

export function storedValueExtensionsContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  if (!ctx.hasTable("products")) {
    return [];
  }

  return [
    {
      name: "issue_stored_value_for_invoice",
      args: ["{id}", "uuid", "jsonb"],
      returns: "jsonb",
    },
  ];
}
