import type { BlockSqlContext } from "../context.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { activeMembership, fail, SERVICE_CALLER } from "../shared.ts";

const IDENT = /^[a-z_][a-z0-9_]*$/;

/**
 * `options.privateColumns`: profile columns the `authenticated` role gets no
 * select grant on, so other users can't read them through the table; the user
 * reads their own through `my_profile()`. Each must be a column of the table.
 */
export function privateColumns(
  ctx: BlockSqlContext,
  all: readonly string[],
): readonly string[] {
  const where = "blocks.profiles.options.privateColumns";

  return ctx.list("privateColumns", []).map((name) => {
    if (!IDENT.test(name) || name.length > 63) {
      throw new TypeError(`${where}: "${name}" is not a valid column name`);
    }

    const quoted = sqlIdent(name);

    if (!all.includes(quoted)) {
      throw new TypeError(
        `${where}: "${name}" is not a column of the profiles table`,
      );
    }

    return quoted;
  });
}

/**
 * `options.emailReadPermission`: `profile_emails(tenant)` returns the emails of
 * the tenant's members to a caller who holds this permission there.
 */
export function memberEmails(ctx: BlockSqlContext): string {
  const permission = ctx.text("emailReadPermission", "");
  const where = "blocks.profiles.options.emailReadPermission";

  if (permission === "") {
    return "";
  }

  if (!ctx.has("profiles", "email")) {
    throw new TypeError(`${where} needs the profiles email column`);
  }

  if (!ctx.installed("memberships")) {
    throw new TypeError(`${where} needs the tenant module`);
  }

  const tenant = ctx.of("memberships");
  const m = tenant.table("memberships");
  const mt = tenant.col("memberships", "tenant");
  const mu = tenant.col("memberships", "user");
  const t = ctx.table("profiles");
  const key = ctx.col("profiles", "key");
  const email = ctx.col("profiles", "email");
  const fn = ctx.fn("profile_emails");

  return `
-- The emails of a tenant's members, for a caller who holds ${permission} there
-- (blocks.profiles.options.emailReadPermission) or the service role.
create or replace function ${fn}(tenant ${ctx.idType})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", "profile_emails.tenant", sqlString(permission))}) then
    ${fail("PROFILE_FORBIDDEN", "Not allowed to read the members' emails")}
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('userId', p.${key}, 'email', p.${email}) order by p.${email})
    from ${t} p
    where p.${key} in (select mm.${mu} from ${m} mm where mm.${mt} = profile_emails.tenant${activeMembership(ctx, "mm")})
  ), '[]'::jsonb);
end;
$$;
revoke execute on function ${fn}(${ctx.idType}) from public, anon;
grant execute on function ${fn}(${ctx.idType}) to authenticated, service_role;
`;
}
