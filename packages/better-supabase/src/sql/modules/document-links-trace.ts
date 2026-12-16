import type { BlockSqlContext } from "../context.ts";
import type { LinkType } from "./document-links-types.ts";

import { subjectPermissionKey } from "../../core/subject-permission.ts";
import { sqlIdent, sqlString } from "../../core/template.ts";
import { SERVICE_CALLER, fail, userGrant } from "../shared.ts";
import { subjectInTenant } from "../subject-check-sql.ts";
import { registeredSubjects } from "../subject-registry.ts";
import { moduleOperations } from "./permissions-model.ts";

/** How many documents one trace returns before it stops. */
const TRACE_LIMIT = 500;

/** How far a trace walks. */
const TRACE_DEPTH = { default: 20, max: 50 } as const;

/**
 * The permission key that reads each known type: what its block contributed,
 * else the `permissions.read` of its `config.recordTypes` entry. A type of the
 * app's own without either is missing.
 */
function readKeys(
  ctx: BlockSqlContext,
  types: readonly LinkType[],
): ReadonlyMap<string, string> {
  const keys = new Map<string, string>();

  for (const subject of registeredSubjects(ctx.subjects, ctx.naming)) {
    const key = subjectPermissionKey(subject.config.permissions?.["read"]);

    if (key !== undefined) {
      keys.set(subject.type, sqlString(key));
    }
  }

  for (const type of types) {
    if (type.read !== undefined) {
      keys.set(type.type, type.read);
    }
  }

  return keys;
}

/** The types each permission key reads. */
function typesByKey(
  keys: ReadonlyMap<string, string>,
): readonly (readonly [key: string, types: string])[] {
  return [...Map.groupBy(keys, ([, key]) => key)].map(
    ([key, entries]) =>
      [key, entries.map(([type]) => sqlString(type)).join(", ")] as const,
  );
}

/**
 * The read policy's condition on a link: `document_links.read`, and the read
 * permission of both document types, so a link never names a document of a kind
 * the caller may not read.
 */
export function linkReadable(
  ctx: BlockSqlContext,
  types: readonly LinkType[],
  read: string,
): string {
  const tenant = ctx.col("links", "tenant");
  const groups = typesByKey(readKeys(ctx, types));

  const visible = (column: string): string =>
    groups
      .map(
        ([key, list]) =>
          `\n    and (${column} not in (${list}) or ${ctx.scope.check(tenant, key)})`,
      )
      .join("");

  return `${ctx.scope.check(tenant, read)}${visible(ctx.col("links", "sourceType"))}${visible(ctx.col("links", "targetType"))}`;
}

/** `x.<id> = <value>` in the id column's own type, so its index serves it. */
export const idMatches = (type: LinkType, value: string): string =>
  `x.${sqlIdent(type.id)} = better_supabase.try_column_type(${value}, (null::${type.table ?? ""}).${sqlIdent(type.id)})`;

/**
 * The functions that walk links without showing a document the caller can't
 * read.
 */
export function traceFunctions(
  ctx: BlockSqlContext,
  types: readonly LinkType[],
): string {
  const links = ctx.table("links");
  const l = (column: string): string => ctx.col("links", column);
  const { idType } = ctx;
  const fn = (name: string): string => ctx.fn(name);

  const read = ctx.permission("read", moduleOperations("document-links").read);

  const groups = typesByKey(readKeys(ctx, types));
  const known = types.filter((type) => type.table !== undefined);
  const tenantOf = (type: LinkType): string => `x.${sqlIdent(type.tenant)}`;

  const can = (tenant: string, permission: string): string =>
    `(${SERVICE_CALLER} or ${ctx.can("tenant", tenant, permission)})`;

  const forbidden = fail(
    "DOCUMENT_LINKS_FORBIDDEN",
    "not allowed to read document links",
  );

  const rows = known
    .map(
      (type) => `  if document_readable.doc_type = ${sqlString(type.type)} then
    return exists (select 1 from ${type.table ?? ""} x where ${idMatches(type, "document_readable.doc_id")} and ${tenantOf(type)} = document_readable.tenant);
  end if;`,
    )
    .join("\n");

  const owned = new Set(known.map((type) => type.type));

  const registered =
    ctx.installed("subjects") &&
    registeredSubjects(ctx.subjects, ctx.naming).some(
      (subject) => !owned.has(subject.type),
    )
      ? `
  return coalesce(${subjectInTenant(ctx, "document_readable.doc_type", "document_readable.doc_id", "document_readable.tenant")}, false);`
      : `
  return false;`;

  return `
-- The document types of which the caller may read none in this organization.
create or replace function ${fn("hidden_document_types")}(tenant ${idType})
returns text[]
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hidden text[] := '{}';
begin${groups
    .map(
      ([key, list]) => `
  if not ${can("hidden_document_types.tenant", key)} then
    v_hidden := v_hidden || array[${list}];
  end if;`,
    )
    .join("")}
  return v_hidden;
end;
$$;
revoke execute on function ${fn("hidden_document_types")}(${idType}) from public, anon, authenticated;

-- Whether the caller can read this document of the organization. It runs as
-- the caller, so the document's own row level security answers. A type no
-- block owns and config.recordTypes does not name is never readable here, and
-- neither is a table the caller has no select on.
create or replace function ${fn("document_readable")}(tenant ${idType}, doc_type text, doc_id text)
returns boolean
language plpgsql
stable
security invoker
set search_path = ''
as $$
begin
${rows}${registered}
exception when insufficient_privilege then
  return false;
end;
$$;
${userGrant(`${fn("document_readable")}(${idType}, text, text)`)}

-- The documents one step from a document: what it was made from (sources) or
-- what was made from it (targets). A pair with several links is one entry,
-- released once all of them are.
create or replace function ${fn("document_neighbors")}(tenant ${idType}, doc_type text, doc_id text, direction text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_hidden text[];
begin
  if not ${can("document_neighbors.tenant", read)} then
    ${forbidden}
  end if;
  v_hidden := ${fn("hidden_document_types")}(document_neighbors.tenant);
  return coalesce((
    select jsonb_agg(jsonb_build_object('type', n.other_type, 'id', n.other_id, 'kind', n.link_kind, 'releasedAt', n.released) order by n.first_at, n.other_type, n.other_id)
    from (
      select case when document_neighbors.direction = 'sources' then x.${l("sourceType")} else x.${l("targetType")} end as other_type,
        case when document_neighbors.direction = 'sources' then x.${l("sourceId")} else x.${l("targetId")} end as other_id,
        min(x.${l("kind")}) as link_kind, min(x.${l("createdAt")}) as first_at,
        case when bool_or(x.${l("releasedAt")} is null) then null else max(x.${l("releasedAt")}) end as released
      from ${links} x
      where x.${l("tenant")} = document_neighbors.tenant
        and ((document_neighbors.direction = 'sources' and x.${l("targetType")} = document_neighbors.doc_type and x.${l("targetId")} = document_neighbors.doc_id)
          or (document_neighbors.direction = 'targets' and x.${l("sourceType")} = document_neighbors.doc_type and x.${l("sourceId")} = document_neighbors.doc_id))
        and x.${l("sourceType")} <> all (v_hidden) and x.${l("targetType")} <> all (v_hidden)
      group by 1, 2
    ) n
  ), '[]'::jsonb);
end;
$$;
${userGrant(`${fn("document_neighbors")}(${idType}, text, text, text)`)}

-- The chain a document belongs to, nearest first: direction is sources (what
-- it was made from), targets (what was made from it) or both. Every document
-- in it is one the caller can read. The walk stops at a document they can't,
-- and says nothing about it or about what lies behind it. truncated says that
-- the caller can read more than the trace returned.
create or replace function ${fn("trace_document")}(tenant ${idType}, doc_type text, doc_id text, direction text default 'sources', max_depth integer default ${String(TRACE_DEPTH.default)})
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_documents jsonb := '[]'::jsonb;
  v_seen text[] := array[trace_document.doc_type || ':' || trace_document.doc_id];
  v_depth integer := least(greatest(coalesce(trace_document.max_depth, ${String(TRACE_DEPTH.default)}), 1), ${String(TRACE_DEPTH.max)});
  v_ways text[];
  v_way text;
  v_frontier jsonb;
  v_next jsonb;
  v_from jsonb;
  v_edge jsonb;
  v_truncated boolean := false;
begin
  if not ${can("trace_document.tenant", read)} then
    ${forbidden}
  end if;
  if coalesce(trace_document.direction, '') not in ('sources', 'targets', 'both') then
    ${fail("DOCUMENT_LINKS_INVALID", "direction is sources, targets or both", "22023")}
  end if;
  if not coalesce(${fn("document_readable")}(trace_document.tenant, trace_document.doc_type, trace_document.doc_id), false) then
    ${fail("DOCUMENT_LINKS_NOT_FOUND", "no such document you can read", "P0002")}
  end if;
  v_ways := case when trace_document.direction = 'both' then array['sources', 'targets'] else array[trace_document.direction] end;
  foreach v_way in array v_ways loop
    v_frontier := jsonb_build_array(jsonb_build_object('type', trace_document.doc_type, 'id', trace_document.doc_id));
    -- The step past the last one only asks whether there is more to read.
    for v_step in 1..v_depth + 1 loop
      v_next := '[]'::jsonb;
      for v_from in select e from jsonb_array_elements(v_frontier) e loop
        for v_edge in select e from jsonb_array_elements(${fn("document_neighbors")}(trace_document.tenant, v_from ->> 'type', v_from ->> 'id', v_way)) e loop
          continue when ((v_edge ->> 'type') || ':' || (v_edge ->> 'id')) = any (v_seen);
          v_seen := v_seen || ((v_edge ->> 'type') || ':' || (v_edge ->> 'id'));
          continue when not coalesce(${fn("document_readable")}(trace_document.tenant, v_edge ->> 'type', v_edge ->> 'id'), false);
          if v_step > v_depth then
            v_truncated := true;
            continue;
          end if;
          if jsonb_array_length(v_documents) >= ${String(TRACE_LIMIT)} then
            return jsonb_build_object('documents', v_documents, 'truncated', true);
          end if;
          v_documents := v_documents || jsonb_build_array(v_edge || jsonb_build_object('depth', v_step,
            'direction', v_way, 'via', jsonb_build_object('type', v_from ->> 'type', 'id', v_from ->> 'id')));
          v_next := v_next || jsonb_build_array(v_edge);
        end loop;
      end loop;
      exit when jsonb_array_length(v_next) = 0;
      v_frontier := v_next;
    end loop;
  end loop;
  return jsonb_build_object('documents', v_documents, 'truncated', v_truncated);
end;
$$;
${userGrant(`${fn("trace_document")}(${idType}, text, text, text, integer)`)}
`;
}
