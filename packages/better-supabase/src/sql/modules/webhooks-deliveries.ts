import type { BlockSqlContext } from "../context.ts";
import type { HookNames } from "./webhooks-sql.ts";

import { loadRecordUnguarded } from "../record-guard.ts";
import {
  conflict,
  endedSessionCheck,
  fail,
  SERVICE_CALLER,
} from "../shared.ts";
import { endpointTenant, grants, guard, hidden } from "./webhooks-sql.ts";

const VARIABLES = "#variable_conflict use_column";

function redeliver(ctx: BlockSqlContext, n: HookNames): string {
  const fn = ctx.fn("redeliver_webhook");
  const v = (logical: string) => n.col("deliveries", logical);
  const d = (logical: string) => n.col("endpoints", logical);

  const owner = n.owned
    ? `
  if exists (
    select 1 from ${n.table("endpoints")} d
    where d.${d("id")} = v_endpoint and d.${d("ownerChangedAt")} > v_created
  ) then
    ${conflict("WEBHOOK_DELIVERY_OWNER_CHANGED", "The endpoint changed owner after this delivery was queued")}
  end if;`
    : "";

  const resets = [
    `${v("status")} = ${n.status("pending")}`,
    `${v("attempt")} = 0`,
    `${v("availableAt")} = now()`,
    `${v("leasedUntil")} = null`,
    ...(n.has("deliveries", "processedAt")
      ? [`${v("processedAt")} = null`]
      : []),
    ...(n.has("deliveries", "lastError") ? [`${v("lastError")} = null`] : []),
    ...(n.has("deliveries", "updatedAt") ? [`${v("updatedAt")} = now()`] : []),
  ];

  return `
-- Queues a finished delivery again, e.g. after the receiver fixed a bug.
create or replace function ${fn}(delivery uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
${VARIABLES}
declare
  v_endpoint uuid;
  v_status text;
  v_created timestamptz;
  v_tenant ${ctx.idType};
  v_enabled boolean;
begin${endedSessionCheck(ctx)}
  ${loadRecordUnguarded(
    `select v.${v("endpoint")}, v.${v("status")}, v.${v("createdAt")} into v_endpoint, v_status, v_created
  from ${n.table("deliveries")} v where v.${v("id")} = redeliver_webhook.delivery;`,
    fail("WEBHOOK_DELIVERY_NOT_FOUND", "Webhook delivery not found", "P0002"),
    "guard in function",
  )}
  ${endpointTenant(n, "v_endpoint")}
  ${hidden(n, "v_tenant", fail("WEBHOOK_DELIVERY_NOT_FOUND", "Webhook delivery not found", "P0002"))}
  ${guard(n, "v_tenant", "manage")}
  if v_status in (${n.status("pending")}, ${n.status("delivering")}) then
    ${conflict("WEBHOOK_DELIVERY_IN_PROGRESS", "The delivery is still in progress")}
  end if;
  if not v_enabled then
    ${fail("WEBHOOK_ENDPOINT_DISABLED", "Webhook endpoint is disabled", "55000")}
  end if;${owner}
  update ${n.table("deliveries")} v
  set ${resets.join(", ")}
  where v.${v("id")} = redeliver_webhook.delivery;
  return redeliver_webhook.delivery;
end;
$$;
${grants(fn, "uuid", true)}`;
}

function getDelivery(ctx: BlockSqlContext, n: HookNames): string {
  const fn = ctx.fn("get_webhook_delivery");
  const v = (logical: string) => n.col("deliveries", logical);

  const optional = (logical: string, key: string): string[] =>
    n.has("deliveries", logical) ? [`'${key}', v.${v(logical)}`] : [];

  const fields = [
    `'id', v.${v("id")}`,
    `'endpointId', v.${v("endpoint")}`,
    `'type', v.${v("type")}`,
    `'status', v.${v("status")}`,
    `'attempt', v.${v("attempt")}`,
    ...optional("responseStatus", "responseStatus"),
    ...optional("durationMs", "durationMs"),
    ...optional("lastError", "lastError"),
    ...optional("processedAt", "processedAt"),
    `'createdAt', v.${v("createdAt")}`,
  ];

  const permission = n.has("deliveries", "readPermission")
    ? `coalesce(v.${v("readPermission")}, ${n.viewPermission})`
    : n.viewPermission;

  const payload = n.has("endpoints", "tenant")
    ? `(${SERVICE_CALLER}) or ${n.canWith("v_tenant", permission)}`
    : SERVICE_CALLER;

  return `
-- One delivery as the caller may read it (a member with the read permission, or
-- the service), or null; the job source of dispatch_webhook and redeliver_webhook.
-- The payload is in it only for a caller who may read what the event carries:
-- the permission the event was published with.
create or replace function ${fn}(delivery uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
${VARIABLES}
declare
  v_endpoint uuid;
  v_tenant ${ctx.idType};
  v_enabled boolean;
begin${endedSessionCheck(ctx)}
  ${loadRecordUnguarded(
    `select v.${v("endpoint")} into v_endpoint
  from ${n.table("deliveries")} v where v.${v("id")} = get_webhook_delivery.delivery;`,
    "return null;",
    "guard in function",
  )}
  ${endpointTenant(n, "v_endpoint")}
  ${hidden(n, "v_tenant", "return null;")}
  return (
    select jsonb_build_object(${fields.join(", ")})
      || case when ${payload} then jsonb_build_object('payload', v.${v("payload")}) else '{}'::jsonb end
    from ${n.table("deliveries")} v where v.${v("id")} = get_webhook_delivery.delivery
  );
end;
$$;
${grants(fn, "uuid", true)}`;
}

/** `redeliver_webhook` and `get_webhook_delivery`. */
export function deliveryFunctions(ctx: BlockSqlContext, n: HookNames): string {
  return [redeliver(ctx, n), getDelivery(ctx, n)].join("\n");
}
