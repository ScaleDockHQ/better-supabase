import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { roleThrough, roleThroughTable } from "./memberships.ts";
import { roleValue, tenantRoleScope } from "./organizations-roles.ts";
import {
  accessModel,
  OPERATIONS,
  roleNames,
  roleScopeIs,
} from "./permissions-model.ts";
import { providerPlatformRoles } from "./permissions-platform.ts";

/**
 * The catalog role id for a key or id, in `scope`, among `tenant`'s roles when
 * given; `roleValue` in other models.
 */
function roleIn(
  ctx: BlockSqlContext,
  expr: string,
  scope: "tenant" | "platform",
  tenant?: string,
): string {
  if (accessModel(ctx) !== "catalog") {
    return roleValue(ctx, expr, tenant);
  }

  const scoped = roleScopeIs(ctx, "r", scope);

  if (!scoped) {
    return roleValue(ctx, expr, tenant);
  }

  const access = ctx.of("permissions");
  const rolesTable = access.table("roles");
  const rid = access.col("roles", "id");
  const key = access.col("roles", "key");
  const text = `(${expr})::text`;
  const typed = `better_supabase.try_column_type(${text}, (null::${rolesTable}).${rid})`;
  const own = tenantRoleScope(ctx, tenant);

  return `(select r.${rid} from ${rolesTable} r where (r.${rid} = ${typed} or r.${key} = ${text}) and ${scoped}${own.where} order by coalesce(r.${rid} = ${typed}, false) desc${own.order} limit 1)`;
}

/**
 * Where an accepted platform invitation assigns its role, and the checks around
 * it.
 */
export interface PlatformAssignment {
  /** The stored role for a role name or id; null when it is unknown. */
  value(expr: string): string;
  /** The assignment table's role value for an invitation's stored role. */
  assign(stored: string): string;
  /**
   * Whether `member` may assign the stored role `stored`; `undefined` for no
   * ceiling.
   */
  canAssign(member: string, stored: string): string | undefined;
  inviterCanAssign(member: string, stored: string): string | undefined;
  readonly table: string;
  readonly user: string;
  readonly role: string;
  /** Whether the inviter's authority can be checked again at accept. */
  readonly recheck: boolean;
}

/**
 * Why `blocks.invitations.options.platformRoles.through` needs `where`: its
 * table also holds the tenant roles of
 * `blocks.memberships.options.roleThrough`. `undefined` when it doesn't.
 */
export function platformRolesProblem(ctx: BlockSqlContext): string | undefined {
  const through = providerPlatformRoles(ctx)?.through;

  if (!through || through.where) {
    return undefined;
  }

  if (roleThroughTable(ctx.of("memberships"))?.table !== through.table) {
    return undefined;
  }

  return `blocks.invitations.options.platformRoles.through.where: ${through.table} also holds the tenant roles (blocks.memberships.options.roleThrough), so name the platform roles with a condition such as "{row}.scope = 'platform'"`;
}

export function platformAssignment(ctx: BlockSqlContext): PlatformAssignment {
  const platform = providerPlatformRoles(ctx);

  if (platform) {
    const through = platform.through;
    const problem = platformRolesProblem(ctx);

    if (problem) {
      throw new TypeError(problem);
    }

    const platformOnly = through?.where
      ? ` and (${through.where.replaceAll("{row}", "r")})`
      : "";

    const name = (stored: string) =>
      through
        ? `(select r.${through.column}::text from ${through.table} r where r.${through.id} = better_supabase.try_column_type((${stored})::text, (null::${through.table}).${through.id}))`
        : `(${stored})::text`;

    return {
      value: (expr) => {
        if (!through) {
          return expr;
        }

        const exprText = `(${expr})::text`;
        const typedExpr = `better_supabase.try_column_type(${exprText}, (null::${through.table}).${through.id})`;

        return `(select r.${through.id} from ${through.table} r where (r.${through.id} = ${typedExpr} or r.${through.column}::text = ${exprText})${platformOnly} order by coalesce(r.${through.id} = ${typedExpr}, false) desc limit 1)`;
      },
      assign(stored) {
        return this.value(stored);
      },
      canAssign: (member, stored) =>
        platform.canAssign === undefined
          ? undefined
          : `coalesce((${platform.canAssign
              .replaceAll("{user}", member)
              .replaceAll("{roles}", `array[${name(stored)}]::text[]`)
              .replaceAll("{role}", name(stored))}), false)`,
      inviterCanAssign: (member, stored) => {
        const template = platform.canAssign?.includes("{user}")
          ? platform.canAssign
          : platform.canAssignFor;

        return template === undefined
          ? undefined
          : `coalesce((${template
              .replaceAll("{user}", member)
              .replaceAll("{roles}", `array[${name(stored)}]::text[]`)
              .replaceAll("{role}", name(stored))}), false)`;
      },
      table: platform.table,
      user: platform.user,
      role: platform.role,
      recheck: false,
    };
  }

  const access = ctx.of("permissions");

  return {
    value: (expr) => roleIn(ctx, expr, "platform"),
    assign: (stored) => roleValue(ctx, stored, undefined, false),
    canAssign: (member, stored) =>
      `better_supabase.platform_can_assign(${member}, ${stored}::text)`,
    inviterCanAssign: (member, stored) =>
      `better_supabase.platform_can_assign(${member}, ${stored}::text)`,
    table: access.table("platformAssignments"),
    user: access.col("platformAssignments", "user"),
    role: access.col("platformAssignments", "role"),
    recheck: true,
  };
}

/**
 * The `bsb_role_scope` trigger on `platformRoles.table` under the `provider`
 * model: with `platformRoles.through.where`, every write (the service role's
 * too) stores a role that the condition names. Removed when `where` is unset.
 */
export function platformRoleScope(ctx: BlockSqlContext): string {
  const platform = providerPlatformRoles(ctx);

  if (!platform) {
    return "";
  }

  const through = platform.through;
  const fn = ctx.fn("platform_role_scope");
  const trigger = ctx.trigger("role_scope");

  if (!through?.where) {
    return `
drop trigger if exists ${trigger} on ${platform.table};
drop function if exists ${fn}();
`;
  }

  return `
-- blocks.invitations.options.platformRoles.through.where names the
-- platform roles. Every write to ${platform.table} stores one of them,
-- whoever writes it: a client policy, the service role or an admin connection.
create or replace function ${fn}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.${platform.role} is not null and not exists (
    select 1 from ${through.table} r
    where r.${through.id} = better_supabase.try_column_type(new.${platform.role}::text, (null::${through.table}).${through.id}) and (${through.where.replaceAll("{row}", "r")})
  ) then
    raise exception 'Role % is not a platform role', new.${platform.role}
      using errcode = '23514', hint = 'PLATFORM_ROLE_SCOPE';
  end if;
  return new;
end;
$$;
revoke execute on function ${fn}() from public, anon, authenticated;
drop trigger if exists ${trigger} on ${platform.table};
create trigger ${trigger} before insert or update of ${platform.role} on ${platform.table}
  for each row execute function ${fn}();
`;
}

export const invitePlatform = (ctx: BlockSqlContext): string =>
  ctx.permission("invitePlatform", OPERATIONS["invitations.invitePlatform"]);

/**
 * `invitee_role` as the tenant table stores it, within the tenant in the
 * `tenant` variable, and the condition that it is unknown.
 */
export function tenantRole(ctx: BlockSqlContext): {
  readonly stored: string;
  readonly unknownRole: string;
} {
  const model = accessModel(ctx);
  const stored = roleIn(ctx, "invitee_role", "tenant", "tenant");
  const through = roleThrough(ctx.of("memberships")) !== undefined;

  const unknownRole =
    model === "catalog" || through
      ? `${stored} is null`
      : model === "provider"
        ? "false"
        : `not (invitee_role = any (array[${roleNames(ctx).map(sqlString).join(", ")}]::text[]))`;

  return { stored, unknownRole };
}
