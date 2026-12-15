import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlDefinition, BlockSqlLayout } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { tableGlobs } from "../text-edit.ts";
import { qualifiedTable } from "./grants.ts";
import {
  SIGN_IN_POLICY_EVENTS,
  SIGN_IN_POLICY_TABLES,
  signInPolicyContract,
  signInPolicyPermission,
  signInPolicySql,
  signInTenantCheck,
} from "./mfa-sign-in-policy.ts";

/** The `schema.table` names `blocks['mfa'].options.policies` covers. */
export function mfaPolicyTables(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): readonly string[] {
  if (!ctx.flag("policies", false)) {
    return [];
  }

  const exclude = tableGlobs(ctx.list("exclude", []));

  return (layout.declaredTables ?? []).filter(
    (table) => !exclude.some((pattern) => pattern.test(table)),
  );
}

/**
 * The tenant column of a declared table, quoted, when `signInPolicies` is on:
 * the policy then also keeps out rows of a tenant whose sign-in policy the
 * session doesn't meet.
 */
function tenantColumn(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
  table: string,
): string | undefined {
  const column = layout.tenantColumn;

  return ctx.flag("signInPolicies", false) &&
    column !== undefined &&
    layout.declaredColumns?.[table]?.includes(column) === true
    ? sqlIdent(column)
    : undefined;
}

/**
 * `blocks['mfa'].options.policies`: a restrictive MFA policy on every table the
 * schema files create in `schemas`, except `exclude`.
 */
function mfaPolicies(ctx: BlockSqlContext, layout: BlockSqlLayout): string {
  const tables = mfaPolicyTables(ctx, layout);

  if (tables.length === 0) {
    return "";
  }

  const statements = tables.map((table) => {
    const target = qualifiedTable(table);
    const tenant = tenantColumn(ctx, layout, table);

    const condition = `(select better_supabase.mfa_satisfied())${
      tenant === undefined ? "" : ` and ${signInTenantCheck(tenant)}`
    }`;

    return renderPolicy(
      makePolicy({
        table: target,
        name: "bsb_mfa_satisfied",
        roles: ["authenticated"],
        permissive: false,
        using: condition,
        check: condition,
      }),
      { target },
    );
  });

  return `

-- blocks['mfa'].options.policies: every table in the schema files, except
-- blocks['mfa'].options.exclude. \`upgrade\` rewrites these.
${statements.join("\n")}`;
}

export const MFA: BlockSqlDefinition = {
  internal: ["mfa_satisfied"],
  name: "mfa",
  names: {
    events: SIGN_IN_POLICY_EVENTS,
    tables: SIGN_IN_POLICY_TABLES,
    options: ["exclude", "policies", "signInPolicies"],
  },
  title: "MFA enforcement",
  description:
    "mfa_satisfied() for restrictive policies: true when the caller has no verified factor, or verified one in this session (aal2). With signInPolicies, each tenant can also require MFA, a passkey or single sign-on.",
  requires: [],
  integrates: ["memberships", "permissions", "sso"],
  target: "schema",
  contract: signInPolicyContract,
  permissionKeys: (ctx) =>
    ctx.flag("signInPolicies", false)
      ? [
          {
            action: "manageSignInPolicy",
            key: signInPolicyPermission(ctx),
            scope: "tenant",
            setting: "blocks.mfa.permissions.manageSignInPolicy",
          },
        ]
      : [],
  build: (ctx, layout) => `
-- authenticated can't read auth.mfa_factors, so the check runs as the owner.
create or replace function better_supabase.mfa_satisfied()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
    or not exists (
      select 1
      from auth.mfa_factors f
      where f.user_id = auth.uid()
        and f.status = 'verified'
    )
$$;

revoke execute on function better_supabase.mfa_satisfied() from public, anon;
grant execute on function better_supabase.mfa_satisfied() to authenticated;

-- How the user verified in this session, from the token's amr entries. With
-- phishing_resistant, only a WebAuthn verification counts, whether or not the
-- user has other factors. Without it, mfa_satisfied() decides, and with
-- max_age an aal2 session also needs a second factor verified less than
-- max_age ago (NIST SP 800-63B: 12 hours at AAL3). Pass null for no age limit.
--   using ((select better_supabase.mfa_satisfied(true, interval '12 hours')))
create or replace function better_supabase.mfa_satisfied(phishing_resistant boolean, max_age interval)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  with amr as (
    select e ->> 'method' as method, to_timestamp((e ->> 'timestamp')::double precision) as at
    from jsonb_array_elements(
      case when jsonb_typeof(auth.jwt() -> 'amr') = 'array' then auth.jwt() -> 'amr' else '[]'::jsonb end
    ) e
    where jsonb_typeof(e -> 'timestamp') = 'number'
  )
  select case
    when mfa_satisfied.phishing_resistant then exists (
      select 1 from amr
      where amr.method in ('mfa/webauthn', 'webauthn')
        and (mfa_satisfied.max_age is null or amr.at > now() - mfa_satisfied.max_age)
    )
    else better_supabase.mfa_satisfied() and (
      mfa_satisfied.max_age is null
      or coalesce(auth.jwt() ->> 'aal', 'aal1') <> 'aal2'
      or exists (
        select 1 from amr
        where amr.method in ('totp', 'mfa/totp', 'mfa/phone', 'mfa/webauthn', 'webauthn')
          and amr.at > now() - mfa_satisfied.max_age
      )
    )
  end
$$;

revoke execute on function better_supabase.mfa_satisfied(boolean, interval) from public, anon;
grant execute on function better_supabase.mfa_satisfied(boolean, interval) to authenticated;

-- Restrictive, so it applies on top of the table's other policies:
-- create policy mfa_required on public.invoices as restrictive
--   for all to authenticated
--   using ((select better_supabase.mfa_satisfied()))
--   with check ((select better_supabase.mfa_satisfied()));${signInPolicySql(ctx)}${mfaPolicies(ctx, layout)}`,
};
