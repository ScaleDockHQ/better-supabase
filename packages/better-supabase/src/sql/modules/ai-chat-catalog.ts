import type { BlockSqlContext } from "../context.ts";
import type { AiChatNames } from "./ai-chat.ts";

import {
  fail,
  insertExtraColumns,
  raise,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
  pageSize,
} from "../shared.ts";
import { rowJson, writtenPairs } from "./ai-chat-tables.ts";

function modelJson(ctx: BlockSqlContext, row: string): string {
  return rowJson(ctx, "models", row, [
    ["model_id", "id"],
    ["provider", "provider"],
    ["name", "name"],
    ["pricing", "pricing", "'{}'::jsonb"],
    ["capabilities", "capabilities", "'{}'::jsonb"],
    ["plans", "plans"],
    ["enabled", "enabled"],
    ["refreshed_at", "refreshedAt"],
  ]).replace(
    `'plans', ${row}.${ctx.col("models", "plans")}`,
    `'plans', to_jsonb(${row}.${ctx.col("models", "plans")})`,
  );
}

function moderationJson(ctx: BlockSqlContext, row: string): string {
  return rowJson(ctx, "moderation", row, [
    ["id", "id"],
    ["organization_id", "tenant"],
    ["chat_id", "chat"],
    ["message_id", "message"],
    ["user_id", "user"],
    ["stage", "stage"],
    ["category", "category"],
    ["score", "score"],
    ["action", "action"],
    ["created_at", "createdAt"],
  ]);
}

/** The model catalog and the moderation events. */
export function aiChatCatalog(
  ctx: BlockSqlContext,
  names: AiChatNames,
): string {
  const fn = (name: string): string => ctx.fn(name);
  const { t, perm } = names;
  const ch = names.c.chats;
  const mo = names.c.models;
  const md = names.c.moderation;

  const can = (tenant: string, permission: string): string =>
    ctx.scope.can(tenant, permission);

  const entitled = ctx.entitlements("v_tenant");

  const planned = entitled
    ? `(v_tenant is not null and x.${mo.plans} && ${entitled})`
    : "false";

  const serviceOnly = raise(
    "Only the server records this",
    "42501",
    "AI_CHAT_FORBIDDEN",
  );

  const [modelColumns, modelValues] = writtenPairs(ctx, "models", [
    ["id", "\n    e ->> 'id'"],
    [
      "provider",
      "\n    coalesce(e ->> 'provider', split_part(e ->> 'id', '/', 1))",
    ],
    ["name", "\n    coalesce(e ->> 'name', e ->> 'id')"],
    ["pricing", "\n    coalesce(e -> 'pricing', '{}'::jsonb)"],
    ["capabilities", "\n    coalesce(e -> 'capabilities', '{}'::jsonb)"],
    [
      "plans",
      "\n    coalesce(array(select jsonb_array_elements_text(e -> 'plans')), '{}'::text[])",
    ],
    ["enabled", "\n    coalesce((e ->> 'enabled')::boolean, true)"],
  ]);

  const [eventColumns, eventValues] = writtenPairs(ctx, "moderation", [
    [
      "tenant",
      `\n    (record_ai_moderation_event.event ->> 'organization_id')::${ctx.idType}`,
    ],
    ["chat", "\n    (record_ai_moderation_event.event ->> 'chat_id')::uuid"],
    [
      "message",
      `\n    ${names.messages.id("record_ai_moderation_event.event ->> 'message_id'")}`,
    ],
    ["user", "\n    (record_ai_moderation_event.event ->> 'user_id')::uuid"],
    [
      "stage",
      `\n    ${ctx.cast("moderation", "stage", "record_ai_moderation_event.event ->> 'stage'")}`,
    ],
    ["category", "\n    record_ai_moderation_event.event ->> 'category'"],
    ["score", "\n    (record_ai_moderation_event.event ->> 'score')::real"],
    [
      "action",
      `\n    ${ctx.cast("moderation", "action", "record_ai_moderation_event.event ->> 'action'")}`,
    ],
  ]);

  const eventExtras = insertExtraColumns(
    t.moderation,
    names.extras.moderation,
    "coalesce(record_ai_moderation_event.event -> 'fields', '{}'::jsonb)",
  );

  return `-- Upserts models from the gateway (the service role only): models is an
-- array, or an object whose models key holds one. Each element holds id, and optionally provider, name, pricing, capabilities, plans and
-- enabled. prune deletes the models missing from the list.
create or replace function ${fn("upsert_ai_models")}(models jsonb, prune boolean default false)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
  v_models jsonb := case jsonb_typeof(upsert_ai_models.models)
    when 'array' then upsert_ai_models.models
    when 'object' then coalesce(upsert_ai_models.models -> 'models', '[]'::jsonb)
    else '[]'::jsonb
  end;
begin
  if not ${SERVICE_CALLER} then
    ${serviceOnly}
  end if;
  insert into ${t.models} (${modelColumns})
  select${modelValues.replaceAll(", \n", ",\n")}
  from jsonb_array_elements(v_models) e
  where nullif(e ->> 'id', '') is not null
  on conflict (${mo.id}) do update set
    ${mo.provider} = excluded.${mo.provider},
    ${mo.name} = excluded.${mo.name}${["pricing", "capabilities", "refreshedAt"]
      .filter((column) => ctx.has("models", column))
      .map(
        (column) =>
          `,\n    ${ctx.col("models", column)} = ${column === "refreshedAt" ? "now()" : `excluded.${ctx.col("models", column)}`}`,
      )
      .join("")};
  get diagnostics v_count = row_count;
  if upsert_ai_models.prune then
    delete from ${t.models} x
    where x.${mo.id} not in (select e ->> 'id' from jsonb_array_elements(v_models) e where e ->> 'id' is not null);
  end if;
  return v_count;
end;
$$;
${serviceGrant(`${fn("upsert_ai_models")}(jsonb, boolean)`)}

-- The models a tenant may pick: enabled ones with no plans, and, with the
-- entitlements module, those whose plans the tenant holds.
create or replace function ${fn("allowed_ai_models")}(tenant ${ctx.idType} default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType} := allowed_ai_models.tenant;
begin
  if v_tenant is not null and not (${SERVICE_CALLER} or ${can("v_tenant", perm.read)}) then
    v_tenant := null;
  end if;
  return (
    select coalesce(jsonb_agg(${modelJson(ctx, "x")} order by x.${mo.provider}, x.${mo.name}), '[]'::jsonb)
    from ${t.models} x
    where x.${mo.enabled} and (cardinality(x.${mo.plans}) = 0 or ${planned})
  );
end;
$$;
${userGrant(`${fn("allowed_ai_models")}(${ctx.idType})`)}

-- Records a moderation decision (the service role only): event holds
-- organization_id, stage, category, action and optionally chat_id,
-- message_id, user_id and score.
create or replace function ${fn("record_ai_moderation_event")}(event jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t.moderation};
begin
  if not ${SERVICE_CALLER} then
    ${serviceOnly}
  end if;
  insert into ${t.moderation} (${eventColumns}${eventExtras.columns})
  values (${eventValues}${eventExtras.values}
  )
  returning * into v_row;
  return ${moderationJson(ctx, "v_row")};
end;
$$;
${serviceGrant(`${fn("record_ai_moderation_event")}(jsonb)`)}

-- A tenant's moderation decisions, newest first (${perm.moderate}).
create or replace function ${fn("list_ai_moderation_events")}(tenant ${ctx.idType}, size integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (${SERVICE_CALLER} or ${can("list_ai_moderation_events.tenant", perm.moderate)}) then
    ${raise("You may not review moderation here", "42501", "AI_CHAT_FORBIDDEN")}
  end if;
  return (
    select coalesce(jsonb_agg(${moderationJson(ctx, "page")} order by page.${md.createdAt} desc), '[]'::jsonb)
    from (
      select * from ${t.moderation} x
      where x.${md.tenant} = list_ai_moderation_events.tenant
      order by x.${md.createdAt} desc
      limit ${pageSize("list_ai_moderation_events.size", 100, 1000)}
    ) page
  );
end;
$$;
${userGrant(`${fn("list_ai_moderation_events")}(${ctx.idType}, integer)`)}

-- Deletes expired temporary chats, at most batch per call.
create or replace function ${fn("purge_ai_chats")}(batch integer default 1000)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not ${SERVICE_CALLER} then
    ${serviceOnly}
  end if;
  with doomed as (
    select x.${ch.id} from ${t.chats} x
    where x.${ch.temporary} and x.${ch.expiresAt} <= now()
      and not ${ctx.held("ai_chats", `x.${ch.tenant}`)}
    limit greatest(coalesce(purge_ai_chats.batch, 1000), 1)
  )
  delete from ${t.chats} c using doomed where c.${ch.id} = doomed.${ch.id};
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
${serviceGrant(`${fn("purge_ai_chats")}(integer)`)}`;
}

/** The receipts of the notice that a person talks to an AI system. */
/** The AI notice and its receipts. */
export function aiChatNotices(
  ctx: BlockSqlContext,
  names: AiChatNames,
): string {
  const fn = (name: string): string => ctx.fn(name);
  const { t } = names;
  const no = names.c.notices;

  const json = (row: string): string =>
    rowJson(ctx, "notices", row, [
      ["chat_id", "chat"],
      ["user_id", "user"],
      ["version", "version"],
      ["locale", "locale"],
      ["shown_at", "shownAt"],
    ]);

  const [columns, values] = writtenPairs(ctx, "notices", [
    ["chat", "record_ai_notice.chat"],
    ["user", "auth.uid()"],
    ["version", "trim(record_ai_notice.version)"],
    ["locale", "nullif(trim(record_ai_notice.locale), '')"],
  ]);

  return `-- Records that the caller was shown a version of the AI notice in a chat they
-- can read. The first time stands: a second call returns the same receipt. Only
-- a person sees a notice, so an agent acting for them leaves no receipt.
-- @bsb-human-only
create or replace function ${fn("record_ai_notice")}(chat uuid, version text, locale text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${t.notices};
begin
  if auth.uid() is null or not ${fn("ai_chat_can_read")}(record_ai_notice.chat) then
    ${raise("No chat %", "P0002", "AI_CHAT_NOT_FOUND", "record_ai_notice.chat")}
  end if;
  if coalesce(length(trim(record_ai_notice.version)), 0) not between 1 and 100 then
    ${fail("AI_NOTICE_INVALID", "a notice version has 1 to 100 characters", "22023")}
  end if;
  if length(nullif(trim(record_ai_notice.locale), '')) not between 2 and 35 then
    ${fail("AI_NOTICE_INVALID", "a notice locale is a language tag of 2 to 35 characters", "22023")}
  end if;
  insert into ${t.notices} (${columns})
  values (${values})
  on conflict (${no.chat}, ${no.user}, ${no.version}) do nothing;
  select * into v_row from ${t.notices} x
  where x.${no.chat} = record_ai_notice.chat and x.${no.user} = auth.uid() and x.${no.version} = trim(record_ai_notice.version);
  return ${json("v_row")};
end;
$$;
${userGrant(`${fn("record_ai_notice")}(uuid, text, text)`)}

-- The receipts of a chat, oldest first: the caller's own, or everyone's for
-- the service role.
create or replace function ${fn("list_ai_notices")}(chat uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(${json("x")} order by x.${no.shownAt}, x.${no.user}, x.${no.version}), '[]'::jsonb)
  from ${t.notices} x
  where x.${no.chat} = list_ai_notices.chat and (${SERVICE_CALLER} or x.${no.user} = auth.uid());
$$;
${userGrant(`${fn("list_ai_notices")}(uuid)`)}`;
}
