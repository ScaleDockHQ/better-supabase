import type { RecordSharesEvents } from "../../blocks/permissions/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { shareableSubjects } from "../shareable-subjects.ts";
import { fail, SERVICE_CALLER, userGrant } from "../shared.ts";
import { subjectTenant } from "../subject-check-sql.ts";
import { moveSubjectRows, subjectMergeHandler } from "../subject-merge-sql.ts";
import { lockModuleTable } from "./over-app.ts";
import { taskType } from "./tasks.ts";

const PAYLOAD = [
  "organizationId",
  "id",
  "subjectType",
  "subjectId",
  "userId",
  "level",
  "expiresAt",
] as const;

const EVENTS: BlockSqlEvents<RecordSharesEvents> = {
  "record_share.created": { subject: "record-shares", payload: PAYLOAD },
  "record_share.revoked": { subject: "record-shares", payload: PAYLOAD },
};

const NAMES: BlockSqlNames = {
  entities: {
    record_share: { table: "shares", singular: "record_share", primary: true },
  },
  events: EVENTS,
  tables: {
    shares: {
      name: "record_shares",
      app: {},
      lifecycle: { tenant: "tenant", user: "user", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        subjectType: "subject_type",
        subjectId: "subject_id",
        user: "user_id",
        level: "level",
        grantedBy: "granted_by",
        expiresAt: "expires_at",
        createdAt: "created_at",
      },
    },
  },
};

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const shareable = shareableSubjects(ctx.subjects, ctx.naming);

  const shares = ctx.table("shares");
  const s = (column: string): string => ctx.col("shares", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const memberRole = ctx.of("memberships").fn("organization_member_role");

  const index = (suffix: string): string =>
    sqlIdent(`${ctx.tableName("shares").name}_${suffix}`);

  // The permission key that shares one type, as a SQL case over the opted-in
  // types. Null for a type that did not opt in.
  const keyOf = (type: string, pick: "key" | "writeKey" = "key"): string => {
    const whens = shareable.flatMap((each) => {
      const key = each[pick];

      return key === undefined
        ? []
        : [`      when ${sqlString(each.subject.type)} then ${sqlString(key)}`];
    });

    // A case needs one when: with no opted-in type, every type has no key.
    return whens.length === 0
      ? "(null::text)"
      : `(case ${type}\n${whens.join("\n")}\n      else null\n    end)`;
  };

  const shareJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${s("id")}, 'organizationId', ${row}.${s("tenant")}::text, 'subjectType', ${row}.${s("subjectType")}, 'subjectId', ${row}.${s("subjectId")}, 'userId', ${row}.${s("user")}, 'level', ${row}.${s("level")}, 'grantedBy', ${row}.${s("grantedBy")}, 'expiresAt', ${row}.${s("expiresAt")}, 'createdAt', ${row}.${s("createdAt")})`;

  const shareRecord = (
    type: "record_share.created" | "record_share.revoked",
    row: string,
    summary: string,
  ): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${s("tenant")}::text, 'id', ${row}.${s("id")}, 'subjectType', ${row}.${s("subjectType")}, 'subjectId', ${row}.${s("subjectId")}, 'userId', ${row}.${s("user")}, 'level', ${row}.${s("level")}, 'expiresAt', ${row}.${s("expiresAt")})`,
      subject: `'record-shares/' || ${row}.${s("id")}::text`,
      tenant: `${row}.${s("tenant")}`,
      audit: {
        category: "access",
        targetType: "record_share",
        recordId: `${row}.${s("id")}::text`,
        summary: `'${summary} ' || ${row}.${s("subjectType")} || '/' || ${row}.${s("subjectId")}`,
      },
    });

  const allowed = (tenant: string, key: string): string =>
    `(${SERVICE_CALLER} or ${ctx.scope.can(tenant, key)})`;

  // A block that folds the share into its own read policy (tasks) keeps one
  // permissive select policy per table.
  const folded = new Set(
    ctx.installed("tasks") ? [taskType(ctx.of("tasks"))] : [],
  );

  const policies = shareable
    .map(({ subject }) => {
      const target = subject.qualified;

      // A policy that names the table's row type, as `(null::table).id` does,
      // blocks a later `alter table ... add column` on it, so the cast uses the
      // registry's idType or compares the id as text.
      const ids = (level: string): string => {
        const shared = `${fn("shared_record_ids")}(${sqlString(subject.type)}, '${level}')`;

        return subject.config.idType === undefined
          ? `${subject.id}::text = any(array(select r from ${shared} r))`
          : `${subject.id} = any(array(select better_supabase.try_column_type(r, null::${subject.config.idType}) from ${shared} r))`;
      };

      const read = folded.has(subject.type)
        ? ""
        : `drop policy if exists ${index("read")} on ${target};
${renderPolicy(makePolicy({ table: target, name: index("read"), command: "select", roles: ["authenticated"], using: ids("read") }), { target })}
`;

      return `${read}drop policy if exists ${index("write")} on ${target};
${renderPolicy(makePolicy({ table: target, name: index("write"), command: "update", roles: ["authenticated"], using: ids("write"), check: ids("write") }), { target })}`;
    })
    .join("\n");

  return `
-- Internal record shares: one member reaches one record without holding the
-- role that would let them. A share only adds read (or write) on that record,
-- never delete, and it never leaves its tenant: the grantee must be a member,
-- the record must belong to the tenant, every read joins the caller's current
-- memberships, and the generated tenant-scope policies (restrictive) apply to
-- the shares table and to every table that opts in.
create table if not exists ${shares} (
  ${s("id")} uuid primary key default gen_random_uuid(),
  ${s("tenant")} ${idType} not null,
  ${s("subjectType")} text not null check (${s("subjectType")} ~ '^[a-z][a-z0-9_-]{0,62}$'),
  ${s("subjectId")} text not null check (length(${s("subjectId")}) between 1 and 200),
  ${s("user")} uuid not null references auth.users (id) on delete cascade,
  ${s("level")} text not null default 'read' check (${s("level")} in ('read', 'write')),
  ${s("grantedBy")} uuid,
  ${s("expiresAt")} timestamptz,
  ${s("createdAt")} timestamptz not null default now(),
  unique (${s("tenant")}, ${s("subjectType")}, ${s("subjectId")}, ${s("user")})
);
create index if not exists ${index("user_idx")} on ${shares} (${s("user")}, ${s("subjectType")}, ${s("tenant")});
${lockModuleTable(ctx, "shares", { read: true })}
drop policy if exists ${index("read")} on ${shares};
${renderPolicy(makePolicy({ table: shares, name: index("read"), command: "select", roles: ["authenticated"], using: `${s("user")} = (select auth.uid())` }), { target: shares })}

-- The share's tenant must be the record's tenant and the grantee a member of
-- it, whoever writes the row (a share can't be made across organizations).
create or replace function ${fn("record_share_guard")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if ${keyOf(`new.${s("subjectType")}`)} is null then
    ${fail("RECORD_SHARE_TYPE_UNSUPPORTED", "this record type does not take shares", "22023")}
  end if;
  if ${subjectTenant(ctx, `new.${s("subjectType")}`, `new.${s("subjectId")}`)} is distinct from new.${s("tenant")}::text then
    ${fail("RECORD_SHARE_RECORD_NOT_FOUND", "the record does not exist in this organization", "P0002")}
  end if;
  if ${memberRole}(new.${s("tenant")}, new.${s("user")}) is null then
    ${fail("RECORD_SHARE_NOT_A_MEMBER", "only a member of the organization can be given a share", "22023")}
  end if;
  return new;
end;
$$;
drop trigger if exists ${ctx.trigger("record_shares_guard")} on ${shares};
create trigger ${ctx.trigger("record_shares_guard")} before insert or update of ${s("tenant")}, ${s("subjectType")}, ${s("subjectId")}, ${s("user")} on ${shares}
  for each row execute function ${fn("record_share_guard")}();
revoke execute on function ${fn("record_share_guard")}() from public, anon, authenticated;

-- The ids of one record type the caller holds a live share on, at level read
-- (any share) or write (write shares). Only organizations the caller still
-- belongs to count. Policies read it through an InitPlan.
create or replace function ${fn("shared_record_ids")}(subject_type text, level text default 'read')
returns setof text
language sql
stable
security definer
set search_path = ''
as $$
  select x.${s("subjectId")}
  from ${shares} x
  where x.${s("user")} = (select auth.uid())
    and x.${s("subjectType")} = shared_record_ids.subject_type
    and (x.${s("expiresAt")} is null or x.${s("expiresAt")} > now())
    and (shared_record_ids.level = 'read' or x.${s("level")} = 'write')
    and x.${s("tenant")} = any(array(select ${ctx.scope.members()}))
$$;
${userGrant(`${fn("shared_record_ids")}(text, text)`)}

-- Whether the caller holds a live share of at least level on one record of
-- tenant, for function bodies that check a write.
create or replace function ${fn("record_shared")}(tenant text, subject_type text, subject_id text, level text default 'read')
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from ${shares} x
    where x.${s("user")} = (select auth.uid())
      and x.${s("tenant")}::text = record_shared.tenant
      and x.${s("subjectType")} = record_shared.subject_type
      and x.${s("subjectId")} = record_shared.subject_id
      and (x.${s("expiresAt")} is null or x.${s("expiresAt")} > now())
      and (record_shared.level = 'read' or x.${s("level")} = 'write')
      and x.${s("tenant")} = any(array(select ${ctx.scope.members()}))
  )
$$;
${userGrant(`${fn("record_shared")}(text, text, text, text)`)}

-- Gives a member of the organization read or write on one record. Needs the
-- record type's share permission. Sharing the record again replaces the level
-- and the expiry. A write share changes the record but never deletes it.
create or replace function ${fn("share_record")}(tenant ${idType}, subject_type text, subject_id text, grantee uuid, level text default 'read', expires_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := ${keyOf("share_record.subject_type")};
  v_row ${shares}%rowtype;
begin
  if v_key is null then
    ${fail("RECORD_SHARE_TYPE_UNSUPPORTED", "this record type does not take shares", "22023")}
  end if;
  if not ${allowed("share_record.tenant", "v_key")} then
    ${fail("RECORD_SHARE_FORBIDDEN", "not allowed to share this record", "42501")}
  end if;
  if share_record.level not in ('read', 'write') then
    ${fail("RECORD_SHARE_LEVEL_INVALID", "level is read or write", "22023")}
  end if;
  -- Sharing never raises access: a write share needs the key that changes
  -- the record, as the sharer's own.
  if share_record.level = 'write' and ${keyOf("share_record.subject_type", "writeKey")} is not null
    and not ${allowed("share_record.tenant", keyOf("share_record.subject_type", "writeKey"))} then
    ${fail("RECORD_SHARE_FORBIDDEN", "not allowed to share write access to this record", "42501")}
  end if;
  if share_record.expires_at is not null and share_record.expires_at <= now() then
    ${fail("RECORD_SHARE_EXPIRES_IN_PAST", "expires_at must be in the future", "22023")}
  end if;
  if share_record.grantee is not distinct from auth.uid() then
    ${fail("RECORD_SHARE_SELF", "share with someone else", "22023")}
  end if;
  insert into ${shares} as x (${s("tenant")}, ${s("subjectType")}, ${s("subjectId")}, ${s("user")}, ${s("level")}, ${s("grantedBy")}, ${s("expiresAt")})
  values (share_record.tenant, share_record.subject_type, share_record.subject_id, share_record.grantee, share_record.level, auth.uid(), share_record.expires_at)
  on conflict (${s("tenant")}, ${s("subjectType")}, ${s("subjectId")}, ${s("user")}) do update set
    ${s("level")} = excluded.${s("level")},
    ${s("grantedBy")} = excluded.${s("grantedBy")},
    ${s("expiresAt")} = excluded.${s("expiresAt")}
  returning * into v_row;
  ${shareRecord("record_share.created", "v_row", "shared")}
  return ${shareJson("v_row")};
end;
$$;
${userGrant(`${fn("share_record")}(${idType}, text, text, uuid, text, timestamptz)`)}

-- Takes a share back. Needs the record type's share permission, or being the
-- member who granted it.
create or replace function ${fn("revoke_record_share")}(share_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${shares}%rowtype;
begin
  select * into v_row from ${shares} x where x.${s("id")} = revoke_record_share.share_id for update;
  if not found or not (v_row.${s("grantedBy")} is not distinct from auth.uid() and auth.uid() is not null
    or ${allowed(`v_row.${s("tenant")}`, keyOf(`v_row.${s("subjectType")}`))}) then
    return false;
  end if;
  delete from ${shares} x where x.${s("id")} = v_row.${s("id")};
  ${shareRecord("record_share.revoked", "v_row", "revoked the share of")}
  return true;
end;
$$;
${userGrant(`${fn("revoke_record_share")}(uuid)`)}

-- The shares on one record, expired ones included, for its sharing panel.
-- Needs the record type's share permission.
create or replace function ${fn("list_record_shares")}(subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_key text := ${keyOf("list_record_shares.subject_type")};
  v_tenant text := ${subjectTenant(ctx, "list_record_shares.subject_type", "list_record_shares.subject_id")};
begin
  if v_key is null or v_tenant is null or not ${allowed(`v_tenant::${idType}`, "v_key")} then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(${shareJson("x")} order by x.${s("createdAt")}, x.${s("id")}), '[]'::jsonb)
    from ${shares} x
    where x.${s("tenant")}::text = v_tenant
      and x.${s("subjectType")} = list_record_shares.subject_type
      and x.${s("subjectId")} = list_record_shares.subject_id
  );
end;
$$;
${userGrant(`${fn("list_record_shares")}(text, text)`)}

-- The records of one type the caller holds a live share on, with the level,
-- for a "shared with me" list.
create or replace function ${fn("list_shared_with_me")}(subject_type text default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(${shareJson("x")} order by x.${s("createdAt")}, x.${s("id")}), '[]'::jsonb)
  from ${shares} x
  where x.${s("user")} = (select auth.uid())
    and (list_shared_with_me.subject_type is null or x.${s("subjectType")} = list_shared_with_me.subject_type)
    and (x.${s("expiresAt")} is null or x.${s("expiresAt")} > now())
    and x.${s("tenant")} = any(array(select ${ctx.scope.members()}))
$$;
${userGrant(`${fn("list_shared_with_me")}(text)`)}

-- The opted-in tables: a live share adds read, and a write share update.
-- Delete stays with the table's own policies, and the tenant policy on the
-- shares table keeps the rows inside the caller's organizations.
${policies}
${shareMerges(ctx)}`;
}

/** Moves the shares of a merged record to the record it merged into. */
function shareMerges(ctx: BlockSqlContext): string {
  const subjects = shareableSubjects(ctx.subjects, ctx.naming).map(
    ({ subject }) =>
      [
        subject.type,
        { table: `${subject.schema}.${subject.table}`, extra: {} },
      ] as const,
  );

  return subjectMergeHandler(
    ctx,
    subjects,
    moveSubjectRows(
      {
        table: ctx.table("shares"),
        type: ctx.col("shares", "subjectType"),
        id: ctx.col("shares", "subjectId"),
        unique: [ctx.col("shares", "user")],
      },
      "v_type",
    ),
  );
}

function contract(): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "share_record",
      args: ["{id}", "text", "text", "uuid", "text", "timestamptz"],
      returns: "jsonb",
    },
    { name: "revoke_record_share", args: ["uuid"], returns: "boolean" },
    { name: "list_record_shares", args: ["text", "text"], returns: "jsonb" },
    { name: "list_shared_with_me", args: ["text"], returns: "jsonb" },
    {
      name: "record_shared",
      args: ["text", "text", "text", "text"],
      returns: "boolean",
    },
    {
      name: "shared_record_ids",
      args: ["text", "text"],
      returns: "setof text",
    },
  ];
}

export const RECORD_SHARES: BlockSqlDefinition = {
  name: "record-shares",
  scopes: ["tenant"],
  title: "Record shares",
  description:
    "Internal per-record shares: a member of the organization reads or changes one record without holding the role that would let them, never deletes it, and never across organizations. Works with the built-in permissions and with any authorization provider.",
  requires: ["memberships", "permissions"],
  integrates: ["outbox", "audit", "subjects", "tasks"],
  target: "schema",
  modes: ["managed", "custom"],
  names: NAMES,
  contract,
  build,
};
