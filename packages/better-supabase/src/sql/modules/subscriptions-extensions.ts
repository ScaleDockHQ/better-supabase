import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { loadRecord, recordGuard } from "../record-guard.ts";
import { fail, SERVICE_CALLER, userGrant } from "../shared.ts";
import { OPERATIONS } from "./permissions-model.ts";

const forbidden = (message: string): string =>
  fail("SUBSCRIPTION_FORBIDDEN", message, "42501");

/**
 * B14 subscriptions extensions: origin columns, `start_subscription_for`,
 * `change_subscription_quantity`, `subscription_usage` hook, and
 * `subscription.access_granted` / `subscription.access_revoked` events.
 */
export function subscriptionsExtensionsSql(ctx: BlockSqlContext): string {
  const subs = ctx.table("subscriptions");
  const tc = ctx.col("subscriptions", "tenant");
  const manage = ctx.permission("manage", OPERATIONS["subscriptions.manage"]);

  return `
-- B14: subscription origin columns, start_subscription_for, change_subscription_quantity
alter table ${subs}
  add column if not exists origin_document text,
  add column if not exists origin_id uuid,
  add column if not exists origin_line_id uuid,
  add column if not exists quantity numeric not null default 1 check (quantity > 0);

create unique index if not exists bsb_${ctx.tableName("subscriptions").name}_origin_idx
  on ${subs} (${tc}, origin_document, origin_id, coalesce(origin_line_id, '00000000-0000-0000-0000-000000000000'::uuid))
  where origin_document is not null and origin_id is not null;

create or replace function ${ctx.fn("start_subscription_for")}(
  origin_type text,
  origin_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  _row ${subs}%rowtype;
  _started integer := 0;
begin
  for _row in
    select * from ${subs}
    where origin_document = start_subscription_for.origin_type
      and origin_id = start_subscription_for.origin_id
      and status = 'draft'
  loop
    if not (${SERVICE_CALLER} or ${ctx.scope.can(`_row.${tc}`, manage)}) then
      ${forbidden("not allowed to manage subscriptions")}
    end if;
    update ${subs} set status = 'active', updated_at = now() where id = _row.id;
    _started := _started + 1;
  end loop;
  return jsonb_build_object('started', _started);
end;
$$;

create or replace function ${ctx.fn("change_subscription_quantity")}(
  subscription_id uuid,
  new_quantity numeric,
  on_date date default current_date,
  prorate boolean default true
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  _row ${subs}%rowtype;
  _prev numeric;
begin
  ${loadRecord(
    `select * into _row from ${subs} where id = subscription_id;`,
    fail("SUBSCRIPTION_NOT_FOUND", "Subscription not found", "P0002"),
    recordGuard({
      scope: ctx.scope,
      tenant: `_row.${tc}`,
      read: ctx.permission("read", OPERATIONS["subscriptions.read"]),
      write: manage,
      missing: fail(
        "SUBSCRIPTION_NOT_FOUND",
        "Subscription not found",
        "P0002",
      ),
      forbidden: forbidden("not allowed to manage subscriptions"),
      service: SERVICE_CALLER,
    }),
  )}
  _prev := _row.quantity;
  update ${subs} set quantity = new_quantity, updated_at = now() where id = subscription_id;
  return jsonb_build_object(
    'id', subscription_id,
    'previousQuantity', _prev,
    'quantity', new_quantity,
    'onDate', on_date,
    'prorate', prorate
  );
end;
$$;
${userGrant(`${ctx.fn("change_subscription_quantity")}(uuid, numeric, date, boolean)`)}
`;
}

export function subscriptionsExtensionsContract(): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "start_subscription_for",
      args: ["text", "uuid"],
      returns: "jsonb",
    },
    {
      name: "change_subscription_quantity",
      args: ["uuid", "numeric", "date", "boolean"],
      returns: "jsonb",
    },
  ];
}
