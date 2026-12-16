import type { MfaEvents } from "../../blocks/mfa/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";

import { STALE_WRITE, STALE_WRITE_SQLSTATE } from "../../core/stale-write.ts";
import { sqlIdent, sqlString } from "../../core/template.ts";
import { loadRecord } from "../record-guard.ts";
import {
  fail,
  lockTable,
  schemaPreamble,
  SERVICE_CALLER,
  userGrant,
} from "../shared.ts";

const EVENTS: BlockSqlEvents<MfaEvents> = {
  "sign_in_policy.updated": {
    subject: "organizations",
    payload: [
      "organizationId",
      "requiredAal",
      "phishingResistant",
      "requireSso",
      "userId",
    ],
  },
};

export const SIGN_IN_POLICY_EVENTS: BlockSqlEvents<MfaEvents> = EVENTS;

/** The table behind `blocks['mfa'].options.signInPolicies`. */
export const SIGN_IN_POLICY_TABLES: BlockSqlNames["tables"] = {
  signInPolicies: {
    name: "sign_in_policies",
    app: {},
    lifecycle: { tenant: "tenant" },
    columns: {
      tenant: "tenant_id",
      requiredAal: "required_aal",
      phishingResistant: "phishing_resistant",
      requireSso: "require_sso",
      updatedBy: "updated_by",
      createdAt: "created_at",
      updatedAt: "updated_at",
    },
  },
};

/** Whether the installed mfa module keeps a sign-in policy per tenant. */
function signInPoliciesOn(ctx: BlockSqlContext): boolean {
  return ctx.installed("mfa") && ctx.of("mfa").flag("signInPolicies", false);
}

/** The module's own permission: who may change a tenant's sign-in policy. */
export function signInPolicyPermission(ctx: BlockSqlContext): string {
  return ctx.permissionKey("manageSignInPolicy", "sso.manage");
}

export function signInPolicyContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  return ctx.flag("signInPolicies", false)
    ? [
        { name: "sign_in_policy", args: ["{id}"], returns: "jsonb" },
        {
          name: "update_sign_in_policy",
          args: ["{id}", "text", "boolean", "boolean", "timestamptz"],
          returns: "jsonb",
        },
      ]
    : [];
}

/**
 * `sign_in_satisfied(tenant)`: `can()` and `tenant_ids_with()` ask it, so the
 * security definer functions that check a permission follow the tenant's policy
 * as the table policies do. It is plpgsql, because a later file creates the SSO
 * providers it reads.
 */
function signInSatisfiedSql(ctx: BlockSqlContext): string {
  const t = ctx.table("signInPolicies");
  const c = (name: string): string => ctx.col("signInPolicies", name);
  const sso = ctx.installed("sso") ? ctx.of("sso") : undefined;

  const viaSso =
    sso === undefined
      ? "false"
      : `exists (
      select 1
      from jsonb_array_elements(case when jsonb_typeof(v_jwt -> 'amr') = 'array' then v_jwt -> 'amr' else '[]'::jsonb end) a(entry)
      join ${sso.table("providers")} sp on sp.${sso.col("providers", "id")}::text = a.entry ->> 'provider'
      where a.entry ->> 'method' = 'sso/saml'
        and sp.${sso.col("providers", "tenant")} = sign_in_satisfied.tenant
    )`;

  return `
-- Whether this session meets the tenant's sign-in policy. A tenant without one asks nothing. The
-- service role, an API key, a service principal and a support or impersonation
-- session have no sign-in of their own to check; each has its own approval.
create or replace function better_supabase.sign_in_satisfied(tenant ${ctx.idType})
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_jwt jsonb := auth.jwt();
  v_policy record;
begin
  ${loadRecord(
    `select x.${c("requiredAal")} as required_aal, x.${c("phishingResistant")} as phishing_resistant, x.${c("requireSso")} as require_sso
    into v_policy
  from ${t} x
  where x.${c("tenant")} = sign_in_satisfied.tenant;`,
    "return true;",
    `if ${SERVICE_CALLER}
    or jsonb_typeof(v_jwt -> 'api_key') = 'object'
    or coalesce(v_jwt -> 'act' ->> 'kind', '') in ('support', 'impersonation') then
    return true;
  end if;`,
  )}
  if (v_policy.required_aal <> 'aal2' or coalesce(v_jwt ->> 'aal', 'aal1') = 'aal2')
    and (not v_policy.phishing_resistant or better_supabase.mfa_satisfied(true, null::interval))
    and (not v_policy.require_sso or ${viaSso}) then
    return true;
  end if;
  return exists (
    select 1 from auth.users u
    where u.id = auth.uid()
      and u.raw_app_meta_data ->> 'bsb_service_principal' = 'true'
  );
end;
$$;
revoke execute on function better_supabase.sign_in_satisfied(${ctx.idType}) from public, anon;
grant execute on function better_supabase.sign_in_satisfied(${ctx.idType}) to authenticated, service_role;
`;
}

/**
 * The condition \`can()\` and \`tenant_ids_with()\` add for a tenant
 * expression.
 */
export const signInMatch = (ctx: BlockSqlContext, tenant: string): string =>
  signInPoliciesOn(ctx)
    ? `\n    and better_supabase.sign_in_satisfied(${tenant})`
    : "";

/** The tenant check the generated restrictive policies add. */
export const signInTenantCheck = (column: string): string =>
  `(${column} is null or ${column} <> all(array(select better_supabase.sign_in_blocked_ids())))`;

/** `blocks['mfa'].options.signInPolicies`: the table and its functions. */
export function signInPolicySql(ctx: BlockSqlContext): string {
  if (!ctx.flag("signInPolicies", false)) {
    return "";
  }

  for (const module of ["memberships", "permissions"]) {
    if (!ctx.installed(module)) {
      throw new TypeError(
        `blocks.mfa.options.signInPolicies keeps a policy per tenant, so it needs the ${module} module`,
      );
    }
  }

  const id = ctx.idType;
  const fn = (name: string): string => ctx.fn(name);
  const t = ctx.table("signInPolicies");
  const c = (name: string): string => ctx.col("signInPolicies", name);
  const memberIds = ctx.of("memberships").fn("member_organization_ids");
  const sso = ctx.installed("sso");

  const json = (tenant: string): string =>
    `jsonb_build_object(
    'tenant_id', ${tenant}::text,
    'required_aal', coalesce(v_row.${c("requiredAal")}, 'aal1'),
    'phishing_resistant', coalesce(v_row.${c("phishingResistant")}, false),
    'require_sso', coalesce(v_row.${c("requireSso")}, false),
    'satisfied', better_supabase.sign_in_satisfied(${tenant}),
    'updated_at', v_row.${c("updatedAt")}
  )`;

  return `

${schemaPreamble(ctx)}
-- blocks['mfa'].options.signInPolicies: what a tenant asks of every member's
-- session. A tenant without a row asks nothing.
create table if not exists ${t} (
  ${c("tenant")} ${id} primary key,
  ${c("requiredAal")} text not null default 'aal1' check (${c("requiredAal")} in ('aal1', 'aal2')),
  ${c("phishingResistant")} boolean not null default false,
  ${c("requireSso")} boolean not null default false,
  ${c("updatedBy")} uuid references auth.users (id) on delete set null,
  ${c("createdAt")} timestamptz not null default now(),
  ${c("updatedAt")} timestamptz not null default now()
);
create index if not exists ${sqlIdent(`${ctx.tableName("signInPolicies").name}_updated_by_idx`)} on ${t} (${c("updatedBy")}) where ${c("updatedBy")} is not null;
${lockTable(t)}
${signInSatisfiedSql(ctx)}
-- The caller's tenants whose sign-in policy this session does not meet, for
-- restrictive policies. It runs once per statement.
create or replace function better_supabase.sign_in_blocked_ids()
returns setof ${id}
language sql
stable
security definer
set search_path = ''
as $$
  select x.${c("tenant")}
  from ${t} x
  where x.${c("tenant")} in (select ${memberIds}())
    and not better_supabase.sign_in_satisfied(x.${c("tenant")})
$$;
revoke execute on function better_supabase.sign_in_blocked_ids() from public, anon;
grant execute on function better_supabase.sign_in_blocked_ids() to authenticated;

-- mfa_satisfied() for one tenant: also false when the tenant's sign-in policy
-- asks for aal2, a passkey or single sign-on and this session has not got it,
-- even for a user without a factor.
--   using ((select better_supabase.mfa_satisfied('<tenant id>')))
create or replace function better_supabase.mfa_satisfied(tenant ${id})
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select better_supabase.mfa_satisfied() and better_supabase.sign_in_satisfied(mfa_satisfied.tenant)
$$;
revoke execute on function better_supabase.mfa_satisfied(${id}) from public, anon;
grant execute on function better_supabase.mfa_satisfied(${id}) to authenticated;

-- A tenant's sign-in policy, and whether this session meets it. Every member
-- reads it, so the app can ask for the missing step. Null for anyone else.
create or replace function ${fn("sign_in_policy")}(tenant ${id})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row ${t};
begin
  if not (${SERVICE_CALLER}) and not (sign_in_policy.tenant in (select ${memberIds}())) then
    return null;
  end if;
  select * into v_row from ${t} x where x.${c("tenant")} = sign_in_policy.tenant;
  return ${json("sign_in_policy.tenant")};
end;
$$;
${userGrant(`${fn("sign_in_policy")}(${id})`)}

-- Changes a tenant's sign-in policy; a null keeps what it has. A member's own session must meet the new
-- policy, so nobody locks themselves out; the service role can set any.
-- expected_version is the updatedAt the caller read; a changed policy raises STALE_WRITE.
-- @bsb-human-only
create or replace function ${fn("update_sign_in_policy")}(tenant ${id}, required_aal text default null, phishing_resistant boolean default null, require_sso boolean default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${t};
begin
  if not (${SERVICE_CALLER}) and not coalesce(${ctx.scope.can("update_sign_in_policy.tenant", sqlString(signInPolicyPermission(ctx)))}, false) then
    ${fail("SIGN_IN_POLICY_FORBIDDEN", "You may not change this organization's sign-in policy")}
  end if;
  if update_sign_in_policy.required_aal not in ('aal1', 'aal2') then
    ${fail("SIGN_IN_POLICY_INVALID", "The required level is aal1 or aal2", "22023")}
  end if;
${
  sso
    ? ""
    : `  if coalesce(update_sign_in_policy.require_sso, false) then
    ${fail("SIGN_IN_POLICY_INVALID", "Requiring single sign-on needs the sso block", "22023")}
  end if;
`
}  if update_sign_in_policy.expected_version is not null then
    select * into v_row from ${t} x where x.${c("tenant")} = update_sign_in_policy.tenant for update;
    if v_row.${c("updatedAt")} is distinct from update_sign_in_policy.expected_version then
      ${fail(STALE_WRITE, "the sign-in policy changed since it was read", STALE_WRITE_SQLSTATE)}
    end if;
  end if;
  insert into ${t} as x (${c("tenant")}, ${c("requiredAal")}, ${c("phishingResistant")}, ${c("requireSso")}, ${c("updatedBy")})
  values (update_sign_in_policy.tenant, coalesce(update_sign_in_policy.required_aal, 'aal1'), coalesce(update_sign_in_policy.phishing_resistant, false), coalesce(update_sign_in_policy.require_sso, false), auth.uid())
  on conflict (${c("tenant")}) do update set
    ${c("requiredAal")} = coalesce(update_sign_in_policy.required_aal, x.${c("requiredAal")}),
    ${c("phishingResistant")} = coalesce(update_sign_in_policy.phishing_resistant, x.${c("phishingResistant")}),
    ${c("requireSso")} = coalesce(update_sign_in_policy.require_sso, x.${c("requireSso")}),
    ${c("updatedBy")} = excluded.${c("updatedBy")},
    ${c("updatedAt")} = now()
  returning * into v_row;
  if not better_supabase.sign_in_satisfied(update_sign_in_policy.tenant) then
    ${fail("SIGN_IN_POLICY_UNMET", "Sign in the way the new policy asks before you turn it on", "22023")}
  end if;
  ${ctx.record({
    type: "sign_in_policy.updated",
    payload: `jsonb_build_object('organizationId', v_row.${c("tenant")}::text, 'requiredAal', v_row.${c("requiredAal")}, 'phishingResistant', v_row.${c("phishingResistant")}, 'requireSso', v_row.${c("requireSso")}, 'userId', auth.uid())`,
    subject: `'organizations/' || v_row.${c("tenant")}::text`,
    tenant: `v_row.${c("tenant")}`,
    audit: {
      category: "security",
      targetType: "sign_in_policy",
      recordId: `v_row.${c("tenant")}::text`,
      actor: "auth.uid()",
    },
  })}
  return ${json("update_sign_in_policy.tenant")};
end;
$$;
${userGrant(`${fn("update_sign_in_policy")}(${id}, text, boolean, boolean, timestamptz)`)}`;
}
