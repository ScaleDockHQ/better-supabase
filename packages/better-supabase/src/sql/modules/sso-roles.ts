import type { BlockSqlContext } from "../context.ts";
import type { ScimSqlNames } from "./sso-scim-sql.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { fail, lockTable, raise, SERVICE_CALLER } from "../shared.ts";
import { accessModel, roleNames } from "./permissions-model.ts";

export interface Roles {
  readonly owner: string;
  /** Roles SCIM and auto-join may assign, highest first. */
  readonly order: readonly string[];
  readonly fallback: string;
  readonly groups: readonly (readonly [string, string])[];
  /** Whether a group's name grants a role without a mapping. */
  readonly byName: boolean;
}

export function rolesFor(ctx: BlockSqlContext): Roles {
  const model = accessModel(ctx);
  const listed = model === "roles" || model === "catalog";

  if (!listed && ctx.option("roleOrder") === undefined) {
    throw new TypeError(
      `blocks.sso assigns membership roles. Under blocks.permissions.model "${model}" the roles are not in the config, so list the roles SCIM and auto-join may assign in blocks.sso.options.roleOrder, highest first`,
    );
  }

  const owner = ctx.installed("organizations")
    ? ctx.of("organizations").text("ownerRole", "owner")
    : "owner";

  const order = ctx.list(
    "roleOrder",
    listed ? roleNames(ctx).filter((role) => role !== owner) : [],
  );

  if (order.includes(owner)) {
    throw new TypeError(
      `blocks.sso.options.roleOrder must not include the owner role "${owner}"`,
    );
  }

  const fallback = ctx.text("defaultRole", "member");
  const where = "blocks.sso.options";

  if (!order.includes(fallback)) {
    throw new TypeError(
      `${where}.defaultRole "${fallback}" must be one of roleOrder (${order.join(", ")})`,
    );
  }

  const option = ctx.option("groupRoles") ?? {};

  if (typeof option !== "object" || Array.isArray(option)) {
    throw new TypeError(
      `${where}.groupRoles must map SCIM group names to roles`,
    );
  }

  const groups = Object.entries(option).map(([name, role]) => {
    if (typeof role !== "string" || !order.includes(role)) {
      throw new TypeError(
        `${where}.groupRoles["${name}"] must be one of roleOrder (${order.join(", ")})`,
      );
    }

    return [name.toLowerCase(), role] as const;
  });

  const byName = ctx.flag("groupRolesByName", false);

  if (groups.length > 0 && !byName) {
    throw new TypeError(
      `${where}.groupRoles matches groups by name in every organization. Set groupRolesByName: true to keep that, or map groups per organization with updateGroupRole and remove groupRoles`,
    );
  }

  return { owner, order, fallback, groups, byName };
}

/**
 * The role each organization maps a SCIM group to. `create table if not
 * exists`, so the upgrade step can run it before the schema does.
 */
export function groupRolesTable(
  ctx: BlockSqlContext,
  assignable: string,
): string {
  const t = ctx.table("scimGroupRoles");
  const groups = ctx.table("scimGroups");
  const c = (column: string): string => ctx.col("scimGroupRoles", column);
  const { name } = ctx.tableName("scimGroupRoles");
  const createdBy = ctx.has("scimGroupRoles", "createdBy");

  // The app's own table may lack the key that the upserts conflict on.
  const ownKey = ctx.owns("scimGroupRoles")
    ? ""
    : `\ncreate unique index if not exists ${sqlIdent(ctx.naming.rename("bsb_scim_group_roles_key"))} on ${t} (${c("group")});`;

  return `-- Which role a SCIM group grants, chosen by each organization
-- (update_scim_group_role). Two organizations can map a group with the same
-- name to different roles.
create table if not exists ${t} (
  ${c("group")} uuid primary key references ${groups} (${ctx.col("scimGroups", "id")}) on delete cascade,
  ${c("tenant")} ${ctx.idType} not null,
  ${c("role")} text not null check (${c("role")} = any (${assignable})),
${createdBy ? `  ${c("createdBy")} uuid references auth.users (id) on delete set null,\n` : ""}  ${c("createdAt")} timestamptz not null default now()
);
create index if not exists ${sqlIdent(`${name}_tenant_idx`)} on ${t} (${c("tenant")});
${createdBy ? `create index if not exists ${sqlIdent(`${name}_created_by_idx`)} on ${t} (${c("createdBy")}) where ${c("createdBy")} is not null;\n` : ""}${lockTable(t)}${ownKey}`;
}

/** The roles SCIM and auto-join may assign, as a \`text[]\`. */
export const assignableRoles = (roles: Roles): string =>
  `array[${roles.order.map(sqlString).join(", ")}]::text[]`;

/**
 * From 3 to 4: every role a group got by its name becomes a mapping of its
 * organization, so nobody's role changes when the match by name goes off.
 */
export function keepGroupRoles(ctx: BlockSqlContext): string {
  const drop = `drop function if exists ${ctx.fn("scim_group_role")}(text);`;

  if (ctx.mode === "custom") {
    return drop;
  }

  const assignable = assignableRoles(rolesFor(ctx));
  const c = (column: string): string => ctx.col("scimGroupRoles", column);
  const g = (column: string): string => ctx.col("scimGroups", column);

  return `${groupRolesTable(ctx, assignable)}
insert into ${ctx.table("scimGroupRoles")} (${c("group")}, ${c("tenant")}, ${c("role")})
select x.${g("id")}, x.${g("tenant")}, ${ctx.cast("scimGroupRoles", "role", `x.${g("role")}::text`)}
from ${ctx.table("scimGroups")} x
where x.${g("role")}::text = any (${assignable})
on conflict (${c("group")}) do nothing;
${drop}`;
}

/**
 * `list_scim_group_roles` and `update_scim_group_role`, with which an
 * organization reads and changes what its SCIM groups grant.
 */
export function groupRoleFunctions(
  ctx: BlockSqlContext,
  options: {
    readonly assignable: string;
    readonly can: (tenant: string) => string;
    readonly record: ScimSqlNames["record"];
  },
): string {
  const { assignable, can, record } = options;
  const id = ctx.idType;
  const fn = (name: string): string => ctx.fn(name);
  const g = ctx.table("scimGroups");
  const gm = ctx.table("scimMembers");
  const gr = ctx.table("scimGroupRoles");
  const cg = (c: string): string => ctx.col("scimGroups", c);
  const cm = (c: string): string => ctx.col("scimMembers", c);
  const cr = (c: string): string => ctx.col("scimGroupRoles", c);
  const createdBy = ctx.has("scimGroupRoles", "createdBy");

  const groupRoleJson = (group: string): string =>
    `jsonb_build_object(
    'group_id', ${group}.${cg("id")},
    'display_name', ${group}.${cg("displayName")},
    'role', ${group}.${cg("role")}::text,
    'mapped', exists (select 1 from ${gr} r where r.${cr("group")} = ${group}.${cg("id")})
  )`;

  return `-- The organization's SCIM groups with the role each grants, by name. mapped is
-- true when the organization chose the role itself.
create or replace function ${fn("list_scim_group_roles")}(tenant ${id})
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (${SERVICE_CALLER}) and not ${can("list_scim_group_roles.tenant")} then
    ${fail("SSO_FORBIDDEN", "You may not manage this organization's SSO")}
  end if;
  return (
    select coalesce(jsonb_agg(${groupRoleJson("x")} order by lower(x.${cg("displayName")})), '[]'::jsonb)
    from ${g} x where x.${cg("tenant")} = list_scim_group_roles.tenant
  );
end;
$$;

-- Maps a SCIM group to a role in its organization, or to none with a null
-- role, and brings the membership of everyone in it in line. The caller must
-- be allowed to assign the role.
create or replace function ${fn("update_scim_group_role")}(tenant ${id}, group_id uuid, role text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_group ${g};
  v_member uuid;
begin
  if not (${SERVICE_CALLER}) and not ${can("update_scim_group_role.tenant")} then
    ${fail("SSO_FORBIDDEN", "You may not manage this organization's SSO")}
  end if;
  if update_scim_group_role.role is not null and not (update_scim_group_role.role = any (${assignable})) then
    ${raise("A group cannot grant role %", "22023", "SSO_ROLE_INVALID", "update_scim_group_role.role")}
  end if;
  if update_scim_group_role.role is not null
    and not (${SERVICE_CALLER})
    and not coalesce(better_supabase.can_assign(update_scim_group_role.tenant, update_scim_group_role.role), false) then
    ${raise("You may not assign role %", "42501", "SSO_ROLE_FORBIDDEN", "update_scim_group_role.role")}
  end if;
  select * into v_group from ${g} x where x.${cg("tenant")} = update_scim_group_role.tenant and x.${cg("id")} = update_scim_group_role.group_id for update;
  if v_group.${cg("id")} is null then
    ${fail("SCIM_NOT_FOUND", "No SCIM group has this id", "P0002")}
  end if;
  if update_scim_group_role.role is null then
    delete from ${gr} r where r.${cr("group")} = v_group.${cg("id")};
  else
    insert into ${gr} as r (${cr("group")}, ${cr("tenant")}, ${cr("role")}${createdBy ? `, ${cr("createdBy")}` : ""})
    values (v_group.${cg("id")}, v_group.${cg("tenant")}, ${ctx.cast("scimGroupRoles", "role", "update_scim_group_role.role")}${createdBy ? ", auth.uid()" : ""})
    on conflict (${cr("group")}) do update set ${cr("role")} = excluded.${cr("role")};
  end if;
  update ${g} x set ${cg("role")} = ${ctx.cast("scimGroups", "role", `${fn("scim_group_role")}(x.${cg("tenant")}, x.${cg("id")})`)}
  where x.${cg("id")} = v_group.${cg("id")}
  returning * into v_group;
  for v_member in select sm.${cm("member")} from ${gm} sm where sm.${cm("group")} = v_group.${cg("id")} loop
    perform ${fn("scim_sync_member")}(v_member);
  end loop;
  ${record("scim_group.updated", "update_scim_group_role.tenant", `v_group.${cg("id")}`)}
  return ${groupRoleJson("v_group")};
end;
$$;`;
}
