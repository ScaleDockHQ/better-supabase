import type { BlockSqlContext } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  fail,
  lockTable,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
} from "../shared.ts";
import { bankingSql } from "./banking-sql.ts";
import { tenantRefGuard } from "./credentials.ts";

/** The states of a bank connection. */
const CONNECTION_STATUSES = ["active", "expired", "revoked"] as const;

const connectionInvalid = (message: string): string =>
  fail("BANK_CONNECTION_INVALID", message, "22023");

const connectionMissing = fail(
  "BANK_CONNECTION_NOT_FOUND",
  "no bank connection on the account",
  "P0002",
);

/**
 * The bank connections: the link between one bank account and an aggregator's
 * account. The connection holds a `credential_ref` that names the aggregator's
 * tokens in a credential provider, never the tokens, the consent's expiry, and
 * the cursor of the last page imported.
 */
export function bankingConnectionTables(ctx: BlockSqlContext): string {
  const q = bankingSql(ctx);
  const c = (column: string): string => ctx.col("connections", column);
  const { a } = q;
  const connections = ctx.table("connections");

  const name = (suffix: string): string =>
    sqlIdent(`${ctx.tableName("connections").name}_${suffix}`);

  const statuses = CONNECTION_STATUSES.map((value) => `'${value}'`).join(", ");

  const appKey = ctx.owns("connections")
    ? ""
    : `\ncreate unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("connections").name}_tenant_id_key`)} on ${connections} (${c("tenant")}, ${c("id")});`;

  return `
create table if not exists ${connections} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  -- One connection per bank account.
  ${c("account")} uuid not null,
  -- The feed provider's name, such as ponto.
  ${c("provider")} text not null check (${c("provider")} ~ '^[a-z][a-z0-9-]{0,39}$'),
  -- The provider's id of the account.
  ${c("providerRef")} text not null check (length(${c("providerRef")}) between 1 and 200),
  -- Names the provider's tokens in a CredentialProvider, such as Vault; the
  -- tokens are never stored here.
  ${c("credentialRef")} jsonb not null check (jsonb_typeof(${c("credentialRef")}) = 'object' and ${c("credentialRef")} ? 'provider'),
  -- When the account holder's consent ends (PSD2 consents last 180 days).
  ${c("consentExpiresAt")} timestamptz,
  -- Set when bank_connection.renewal_requested went out for this consent.
  ${c("renewalNotifiedAt")} timestamptz,
  -- The provider's cursor after the last page imported.
  ${c("cursor")} text check (${c("cursor")} is null or length(${c("cursor")}) <= 2000),
  ${c("lastSyncedAt")} timestamptz,
  ${c("status")} text not null default 'active' check (${c("status")} in (${statuses})),
  ${c("createdAt")} timestamptz not null default now(),
  ${c("updatedAt")} timestamptz not null default now(),
  unique (${c("tenant")}, ${c("id")}),
  unique (${c("account")}),
  foreign key (${c("tenant")}, ${c("account")}) references ${q.accounts} (${a("tenant")}, ${a("id")}) on delete cascade
);${appKey}
create index if not exists ${name("account_idx")} on ${connections} (${c("tenant")}, ${c("account")});
create index if not exists ${name("expiry_idx")} on ${connections} (${c("consentExpiresAt")}) where ${c("status")} = 'active' and ${c("renewalNotifiedAt")} is null and ${c("consentExpiresAt")} is not null;
${lockTable(connections, { read: false })}
${renderPolicy(
  makePolicy({
    table: ctx.table("connections"),
    name: ctx.owns("connections")
      ? name("read")
      : sqlIdent(`bsb_${ctx.tableName("connections").name}_read`),
    command: "select",
    roles: ["authenticated"],
    using: ctx.scope.check(c("tenant"), q.import),
  }),
  { target: ctx.table("connections") },
)}
`;
}

/** The functions that save, read and delete a connection and sweep consents. */
export function bankingConnectionFunctions(ctx: BlockSqlContext): string {
  const q = bankingSql(ctx);
  const c = (column: string): string => ctx.col("connections", column);
  const { a } = q;
  const fn = (name: string): string => ctx.fn(name);
  const connections = ctx.table("connections");

  const json = (row: string): string =>
    `jsonb_build_object('id', ${row}.${c("id")}, 'organizationId', ${row}.${c("tenant")}, 'accountId', ${row}.${c("account")}, 'provider', ${row}.${c("provider")}, 'providerRef', ${row}.${c("providerRef")}, 'credentialRef', ${row}.${c("credentialRef")}, 'consentExpiresAt', ${row}.${c("consentExpiresAt")}, 'renewalNotifiedAt', ${row}.${c("renewalNotifiedAt")}, 'cursor', ${row}.${c("cursor")}, 'lastSyncedAt', ${row}.${c("lastSyncedAt")}, 'status', ${row}.${c("status")}, 'createdAt', ${row}.${c("createdAt")}, 'updatedAt', ${row}.${c("updatedAt")})`;

  const accountOf = (arg: string): string => `
  select * into v_account from ${q.accounts} x where x.${a("id")} = ${arg};
  if not found then
    ${q.accountMissing}
  end if;
  ${q.hidden(`v_account.${a("tenant")}`, q.accountMissing, q.import, "not allowed to manage bank connections")}`;

  const eventPayload = `jsonb_build_object('organizationId', v_row.${c("tenant")}, 'id', v_row.${c("id")}, 'accountId', v_row.${c("account")}, 'provider', v_row.${c("provider")}, 'consentExpiresAt', v_row.${c("consentExpiresAt")}, 'expired', v_row.${c("status")} = 'expired')`;

  return `
-- Saves the connection of a bank account to a feed provider:
-- { provider, providerRef, credentialRef, consentExpiresAt, cursor,
-- lastSyncedAt, status }. A key left out keeps its value; a new consentExpiresAt
-- makes the connection active again and clears its renewal notice, so the
-- renewal sweep warns about the next consent too. credentialRef must carry
-- the organization, as every credential_ref does.
create or replace function ${fn("upsert_bank_connection")}(account_id uuid, connection jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account ${q.accounts}%rowtype;
  v_row ${connections}%rowtype;
  v_old ${connections}%rowtype;
  v_provider text;
  v_expires timestamptz;
  v_status text;
begin${accountOf("upsert_bank_connection.account_id")}
  if jsonb_typeof(upsert_bank_connection.connection) is distinct from 'object' then
    ${connectionInvalid("a connection is an object")}
  end if;
  select * into v_old from ${connections} x where x.${c("account")} = v_account.${a("id")} for update;
  v_provider := coalesce(upsert_bank_connection.connection ->> 'provider', v_old.${c("provider")});
  v_status := coalesce(upsert_bank_connection.connection ->> 'status', 'active');
  if v_provider is null or v_provider !~ '^[a-z][a-z0-9-]{0,39}$'
    or coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old.${c("providerRef")}) is null
    or length(coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old.${c("providerRef")})) > 200
    or coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old.${c("credentialRef")}) is null
    or jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old.${c("credentialRef")})) is distinct from 'object'
    or not (coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old.${c("credentialRef")}) ? 'provider') then
    ${connectionInvalid("a connection needs a provider, a providerRef and a credentialRef object")}
  end if;
  if v_status not in (${CONNECTION_STATUSES.map((value) => `'${value}'`).join(", ")}) then
    ${connectionInvalid("a connection's status is active, expired or revoked")}
  end if;
  ${tenantRefGuard(`coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old.${c("credentialRef")})`, `v_account.${a("tenant")}`)}
  if upsert_bank_connection.connection ? 'consentExpiresAt' then
    v_expires := nullif(upsert_bank_connection.connection ->> 'consentExpiresAt', '')::timestamptz;
  else
    v_expires := v_old.${c("consentExpiresAt")};
  end if;
  insert into ${connections} (${c("tenant")}, ${c("account")}, ${c("provider")}, ${c("providerRef")}, ${c("credentialRef")},
    ${c("consentExpiresAt")}, ${c("cursor")}, ${c("lastSyncedAt")}, ${c("status")})
  values (v_account.${a("tenant")}, v_account.${a("id")}, v_provider,
    coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old.${c("providerRef")}),
    coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old.${c("credentialRef")}),
    v_expires,
    case when upsert_bank_connection.connection ? 'cursor' then nullif(upsert_bank_connection.connection ->> 'cursor', '') else v_old.${c("cursor")} end,
    case when upsert_bank_connection.connection ? 'lastSyncedAt' then nullif(upsert_bank_connection.connection ->> 'lastSyncedAt', '')::timestamptz else v_old.${c("lastSyncedAt")} end,
    v_status)
  on conflict (${c("account")}) do update set
    ${c("provider")} = excluded.${c("provider")},
    ${c("providerRef")} = excluded.${c("providerRef")},
    ${c("credentialRef")} = excluded.${c("credentialRef")},
    ${c("consentExpiresAt")} = excluded.${c("consentExpiresAt")},
    ${c("renewalNotifiedAt")} = case when excluded.${c("consentExpiresAt")} is distinct from ${connections}.${c("consentExpiresAt")} then null else ${connections}.${c("renewalNotifiedAt")} end,
    ${c("cursor")} = excluded.${c("cursor")},
    ${c("lastSyncedAt")} = excluded.${c("lastSyncedAt")},
    ${c("status")} = excluded.${c("status")},
    ${c("updatedAt")} = now()
  returning * into v_row;
  return ${json("v_row")};
end;
$$;
${userGrant(`${fn("upsert_bank_connection")}(uuid, jsonb)`)}

-- The connection of a bank account, or null. It carries the credentialRef, so
-- it takes the permission that saves one.
create or replace function ${fn("get_bank_connection")}(account_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account ${q.accounts}%rowtype;
  v_row ${connections}%rowtype;
begin${accountOf("get_bank_connection.account_id")}
  select * into v_row from ${connections} x where x.${c("account")} = v_account.${a("id")};
  if not found then
    return null;
  end if;
  return ${json("v_row")};
end;
$$;
${userGrant(`${fn("get_bank_connection")}(uuid)`)}

-- Removes the connection of a bank account. The caller revokes the credential
-- in its provider; the transactions stay.
create or replace function ${fn("delete_bank_connection")}(account_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account ${q.accounts}%rowtype;
begin${accountOf("delete_bank_connection.account_id")}
  delete from ${connections} x where x.${c("account")} = v_account.${a("id")};
  if not found then
    ${connectionMissing}
  end if;
end;
$$;
${userGrant(`${fn("delete_bank_connection")}(uuid)`)}

-- Records bank_connection.renewal_requested once for each active connection whose
-- consent ends within within_days days, and marks the ones that already ended
-- expired. The service role calls it on a schedule. Returns the connections it
-- announced. A renewed consent (a new consentExpiresAt) is announced again
-- when it nears its end.
create or replace function ${fn("notify_bank_consents")}(within_days integer default 14)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${connections}%rowtype;
  v_out jsonb := '[]'::jsonb;
begin
  if not (${SERVICE_CALLER}) then
    ${q.forbidden("only the service role announces expiring bank consents")}
  end if;
  if notify_bank_consents.within_days is null or notify_bank_consents.within_days < 0 or notify_bank_consents.within_days > 365 then
    ${connectionInvalid("within_days is between 0 and 365")}
  end if;
  for v_row in
    select * from ${connections} x
    where x.${c("status")} = 'active' and x.${c("renewalNotifiedAt")} is null
      and x.${c("consentExpiresAt")} is not null
      and x.${c("consentExpiresAt")} <= now() + make_interval(days => notify_bank_consents.within_days)
    order by x.${c("consentExpiresAt")}, x.${c("id")}
    for update skip locked
  loop
    update ${connections} x set
      ${c("renewalNotifiedAt")} = now(),
      ${c("status")} = case when v_row.${c("consentExpiresAt")} <= now() then 'expired' else x.${c("status")} end,
      ${c("updatedAt")} = now()
    where x.${c("id")} = v_row.${c("id")}
    returning * into v_row;
    ${ctx.record({
      type: "bank_connection.renewal_requested",
      payload: eventPayload,
      subject: `'bank-connections/' || v_row.${c("id")}::text`,
      tenant: `v_row.${c("tenant")}`,
      audit: false,
    })}
    v_out := v_out || jsonb_build_array(${json("v_row")} - 'credentialRef');
  end loop;
  return v_out;
end;
$$;
${serviceGrant(`${fn("notify_bank_consents")}(integer)`)}
`;
}
