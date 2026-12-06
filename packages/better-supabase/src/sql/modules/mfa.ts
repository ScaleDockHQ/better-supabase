import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlDefinition, BlockSqlLayout } from "../module-types.ts";

import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { tableGlobs } from "../text-edit.ts";
import { qualifiedTable } from "./grants.ts";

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

    return renderPolicy(
      makePolicy({
        table: target,
        name: "bsb_mfa_satisfied",
        roles: ["authenticated"],
        permissive: false,
        using: "(select better_supabase.mfa_satisfied())",
        check: "(select better_supabase.mfa_satisfied())",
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
  names: { tables: {}, options: ["exclude", "policies"] },
  title: "MFA enforcement",
  description:
    "mfa_satisfied() for restrictive policies: true when the caller has no verified factor, or verified one in this session (aal2).",
  requires: [],
  target: "schema",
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

-- Restrictive, so it applies on top of the table's other policies:
-- create policy mfa_required on public.invoices as restrictive
--   for all to authenticated
--   using ((select better_supabase.mfa_satisfied()))
--   with check ((select better_supabase.mfa_satisfied()));${mfaPolicies(ctx, layout)}`,
};
