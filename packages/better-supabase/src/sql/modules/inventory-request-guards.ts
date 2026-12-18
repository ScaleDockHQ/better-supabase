import type { BlockSqlContext } from "../context.ts";

import { fail } from "../shared.ts";

const sqlString = (value: string): string => `'${value.replaceAll("'", "''")}'`;

/**
 * Resolves `blocks.inventory.options.timeZone` to a SQL text expression for the
 * organization's IANA time zone (default `'UTC'`).
 */
function inventoryTimeZoneSql(
  ctx: BlockSqlContext,
  tenantExpr: string,
): string {
  const raw = ctx.option("timeZone");

  if (typeof raw === "string" && raw.length > 0) {
    return sqlString(raw);
  }

  if (typeof raw === "object" && raw !== null && "function" in raw) {
    // SAFETY: checked non-null object with `function` property above.
    const fn = (raw as { readonly function?: unknown }).function;

    if (typeof fn === "string") {
      return `coalesce(${fn}(${tenantExpr}), 'UTC')`;
    }
  }

  return "'UTC'";
}

/** Period check for stock movements when `periods` is installed (B1). */
export function stockPeriodCheckSql(
  ctx: BlockSqlContext,
  tenantExpr: string,
  effectiveAtExpr: string,
): string {
  if (!ctx.installed("periods")) {
    return "";
  }

  const periods = ctx.of("periods");
  const tz = inventoryTimeZoneSql(ctx, tenantExpr);

  return `
  if not ${periods.fn("period_is_open")}(${tenantExpr}, 'inventory', (${effectiveAtExpr} at time zone ${tz})::date) then
    ${fail("STOCK_PERIOD_CLOSED", "the inventory period for effective_at is closed", "55000")}
  end if;`;
}

/**
 * Idempotency guard for stock writes using an advisory transaction lock and
 * `stock_requests` (B1).
 */
export function stockRequestGuardSql(
  ctx: BlockSqlContext,
  options: {
    readonly tenant: string;
    readonly key: string;
    readonly fnName: string;
    readonly fingerprint: string;
    readonly returnExpr: string;
  },
): string {
  const requests = ctx.table("stockRequests");
  const tc = ctx.colName("levels", "tenant");

  return `
  if ${options.key} is not null then
    perform pg_advisory_xact_lock(hashtext('stock_req:' || ${options.tenant}::text || ':' || ${options.key}));
    declare
      v_req record;
    begin
      select q.fn_name, q.fingerprint, q.result into v_req
        from ${requests} q
        where q.${tc} = ${options.tenant} and q.request_key = ${options.key};
      if found then
        if v_req.fn_name <> ${sqlString(options.fnName)} or v_req.fingerprint <> ${options.fingerprint} then
          ${fail("STOCK_REQUEST_REUSED", "idempotency key was already used with different arguments", "23505")}
        end if;
        return ${options.returnExpr};
      end if;
    end;
  end if;`;
}

/** Persists a stock operation's idempotent result into `stock_requests` (B1). */
export function stockRequestSaveSql(
  ctx: BlockSqlContext,
  options: {
    readonly tenant: string;
    readonly key: string;
    readonly fnName: string;
    readonly fingerprint: string;
    readonly resultJson: string;
  },
): string {
  const requests = ctx.table("stockRequests");
  const tc = ctx.colName("levels", "tenant");

  return `
  if ${options.key} is not null then
    insert into ${requests} (${tc}, request_key, fn_name, fingerprint, result)
    values (${options.tenant}, ${options.key}, ${sqlString(options.fnName)}, ${options.fingerprint}, ${options.resultJson})
    on conflict (${tc}, request_key) do nothing;
  end if;`;
}
