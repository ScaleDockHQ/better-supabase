import { fail, userGrant } from "../shared.ts";

export interface PaymentPayoutSqlContext {
  readonly idType: string;
  readonly fn: (name: string) => string;
  readonly can: (tenantExpr: string, permission: string) => string;
  readonly read: string;
  readonly write: string;
  readonly forbidden: (message: string) => string;
  readonly accounts: string;
  readonly payouts: string;
  readonly disputes: string;
  readonly methods: string;
  readonly a: (column: string) => string;
  readonly d: (column: string) => string;
  readonly m: (column: string) => string;
  readonly po: (column: string) => string;
  readonly disputeJson: (alias: string) => string;
  readonly methodJson: (alias: string) => string;
  readonly methodRecord: (type: string, rowVar: string) => string;
  readonly payoutJson: (alias: string) => string;
  readonly payoutRecord: (type: string, rowVar: string) => string;
}

/** `list_payment_methods` and `delete_payment_method` RPCs. */
export function paymentMethodReadDeleteSql(
  ctx: PaymentPayoutSqlContext,
): string {
  const {
    can,
    fn,
    forbidden,
    idType,
    m,
    methodJson,
    methodRecord,
    methods,
    read,
    write,
  } = ctx;

  return `-- A tenant's saved methods, of one payer when payer_type and payer_id are set.
create or replace function ${fn("list_payment_methods")}(tenant ${idType}, payer_type text default null, payer_id text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not ${can("list_payment_methods.tenant", read)} then
    ${forbidden("not allowed to read payments")}
  end if;
  return coalesce((select jsonb_agg(${methodJson("x")} order by x.${m("isDefault")} desc, x.${m("createdAt")}, x.${m("id")})
    from ${methods} x where x.${m("tenant")} = list_payment_methods.tenant
      and (list_payment_methods.payer_type is null or x.${m("payerType")} = list_payment_methods.payer_type)
      and (list_payment_methods.payer_id is null or x.${m("payerId")} = list_payment_methods.payer_id)), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_payment_methods")}(${idType}, text, text)`)}

-- Forgets a saved method. Detaching it at the provider is the caller's step.
create or replace function ${fn("delete_payment_method")}(method_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${methods}%rowtype;
begin
  select * into v_row from ${methods} x where x.${m("id")} = delete_payment_method.method_id for update;
  if not found or not ${can(`v_row.${m("tenant")}`, write)} then
    ${fail("PAYMENT_METHOD_NOT_FOUND", "no such payment method you can change", "P0002")}
  end if;
  delete from ${methods} x where x.${m("id")} = v_row.${m("id")};
  ${methodRecord("payment_method.deleted", "v_row")}
  return ${methodJson("v_row")};
end;
$$;
${userGrant(`${fn("delete_payment_method")}(uuid)`)}`;
}

/** `list_payment_disputes` and `list_payment_payouts` RPCs. */
export function paymentListingsSql(ctx: PaymentPayoutSqlContext): string {
  const {
    can,
    d,
    disputeJson,
    disputes,
    fn,
    forbidden,
    idType,
    payoutJson,
    payouts,
    po,
    read,
  } = ctx;

  return `-- The tenant's disputes, newest first, optionally of one status.
create or replace function ${fn("list_payment_disputes")}(tenant ${idType}, status text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not ${can("list_payment_disputes.tenant", read)} then
    ${forbidden("not allowed to read payments")}
  end if;
  return coalesce((select jsonb_agg(${disputeJson("x")} order by x.${d("createdAt")} desc, x.${d("id")})
    from ${disputes} x where x.${d("tenant")} = list_payment_disputes.tenant
      and (list_payment_disputes.status is null or x.${d("status")} = list_payment_disputes.status)), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_payment_disputes")}(${idType}, text)`)}

-- The tenant's payouts, newest first, optionally of one status.
create or replace function ${fn("list_payment_payouts")}(tenant ${idType}, status text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
  if not ${can("list_payment_payouts.tenant", read)} then
    ${forbidden("not allowed to read payments")}
  end if;
  return coalesce((select jsonb_agg(${payoutJson("x")} order by x.${po("createdAt")} desc, x.${po("id")})
    from ${payouts} x where x.${po("tenant")} = list_payment_payouts.tenant
      and (list_payment_payouts.status is null or x.${po("status")} = list_payment_payouts.status)), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("list_payment_payouts")}(${idType}, text)`)}`;
}

/** The `payout.*` branch inside `apply_payment_event`. */
export function payoutEventBranchSql(ctx: PaymentPayoutSqlContext): string {
  const { a, accounts, payoutJson, payoutRecord, payouts, po } = ctx;

  return `elsif v_type in ('payout.created', 'payout.updated', 'payout.paid', 'payout.failed', 'payout.canceled')
    and coalesce(apply_payment_event.event -> 'payout' ->> 'id', '') <> '' then
    if v_account_ref is not null then
      select * into v_account from ${accounts} x
        where x.${a("provider")} = apply_payment_event.provider and x.${a("reference")} = v_account_ref;
    else
      select * into v_account from ${accounts} x
        where x.${a("provider")} = apply_payment_event.provider and x.${a("isDefault")}
        order by x.${a("createdAt")} limit 1;
    end if;
    if v_account.${a("id")} is null then
      v_outcome := 'ignored';
    else
      insert into ${payouts} as x (${po("tenant")}, ${po("account")}, ${po("provider")}, ${po("reference")}, ${po("amount")}, ${po("currency")}, ${po("status")}, ${po("arrivalDate")}, ${po("failureCode")}, ${po("failureReason")})
      values (
        v_account.${a("tenant")},
        v_account.${a("id")},
        apply_payment_event.provider,
        apply_payment_event.event -> 'payout' ->> 'id',
        coalesce((apply_payment_event.event -> 'payout' ->> 'amount')::bigint, v_amount, 0),
        coalesce(nullif(upper(trim(apply_payment_event.event -> 'payout' ->> 'currency')), ''), 'EUR'),
        case apply_payment_event.event -> 'payout' ->> 'status'
          when 'canceled' then 'cancelled'
          when 'cancelled' then 'cancelled'
          when 'in_transit' then 'in_transit'
          when 'paid' then 'paid'
          when 'failed' then 'failed'
          else 'pending' end,
        (apply_payment_event.event -> 'payout' ->> 'arrivalDate')::date,
        left(nullif(trim(apply_payment_event.event -> 'payout' ->> 'failureCode'), ''), 100),
        left(nullif(trim(apply_payment_event.event -> 'payout' ->> 'failureReason'), ''), 1000)
      )
      on conflict (${po("provider")}, ${po("reference")}) do update set
        ${po("amount")} = excluded.${po("amount")},
        ${po("currency")} = excluded.${po("currency")},
        ${po("status")} = case when x.${po("status")} in ('paid', 'failed', 'cancelled') then x.${po("status")} else excluded.${po("status")} end,
        ${po("arrivalDate")} = coalesce(excluded.${po("arrivalDate")}, x.${po("arrivalDate")}),
        ${po("failureCode")} = coalesce(excluded.${po("failureCode")}, x.${po("failureCode")}),
        ${po("failureReason")} = coalesce(excluded.${po("failureReason")}, x.${po("failureReason")}),
        ${po("updatedAt")} = now()
      returning * into v_payout;
      if v_type = 'payout.created' then
        ${payoutRecord("payment_payout.created", "v_payout")}
      elsif v_type = 'payout.updated' then
        ${payoutRecord("payment_payout.updated", "v_payout")}
      elsif v_type = 'payout.paid' then
        ${payoutRecord("payment_payout.paid", "v_payout")}
      elsif v_type = 'payout.failed' then
        ${payoutRecord("payment_payout.failed", "v_payout")}
      elsif v_type = 'payout.canceled' then
        ${payoutRecord("payment_payout.cancelled", "v_payout")}
      end if;
      v_result := ${payoutJson("v_payout")};
    end if;`;
}
