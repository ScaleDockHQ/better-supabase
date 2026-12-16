import type { BlockSqlContext } from "../context.ts";
import type { DocumentContribution } from "../contributions.ts";
import type { LinkType } from "./document-links-types.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { STORED_LINK_COLUMNS, storedLink } from "../document-type.ts";
import { contributedDocuments } from "./document-links-types.ts";

/** The default types whose entity was renamed, as a SQL case over `column`. */
function renamed(
  documents: readonly DocumentContribution[],
  column: string,
): string {
  const moved = documents.flatMap((document) =>
    document.was === undefined ? [] : [[document.was, document.type] as const],
  );

  return moved.length === 0
    ? column
    : `case ${column} ${moved.map(([was, type]) => `when ${sqlString(was)} then ${sqlString(type)}`).join(" ")} else ${column} end`;
}

/** The `created_from` relations as a stored query: the target is the origin. */
function relationsQuery(ctx: BlockSqlContext): readonly string[] {
  if (!ctx.installed("relations")) {
    return [];
  }

  const relations = ctx.of("relations");

  const r = (column: string): string =>
    `x.${relations.col("relations", column)}`;

  return [
    storedLink({
      tenant: r("tenant"),
      from: { type: r("targetType"), id: r("targetId") },
      to: { type: r("sourceType"), id: r("sourceId") },
      at: relations.has("relations", "createdAt") ? r("createdAt") : "now()",
      source: `${relations.table("relations")} x where ${r("kind")} = 'created_from'`,
    }),
  ];
}

/**
 * Copies the lineage the installed blocks kept before `document-links` was the
 * store: line quantities first, then origin columns and foreign keys, then the
 * `created_from` relations. It runs when the block is installed and when an
 * older install upgrades, and a second run adds nothing. A copied link is
 * `lineage`, or `copy` with its quantity when the old row had one, and is
 * released when its document was cancelled. An origin whose type is no record
 * type name (free text an app wrote) stays in its column only.
 */
export function storedLineage(
  ctx: BlockSqlContext,
  types: readonly LinkType[],
): string {
  const documents = contributedDocuments(ctx);

  const queries = [
    ...documents.flatMap((document) => document.stored ?? []),
    ...relationsQuery(ctx),
  ];

  if (queries.length === 0) {
    return "";
  }

  const links = ctx.table("links");
  const l = (column: string): string => ctx.col("links", column);
  const check = ctx.trigger("document_links_check");

  const copied = queries
    .map(
      (query) => `
insert into ${links} (${l("tenant")}, ${l("sourceType")}, ${l("sourceId")}, ${l("sourceLine")}, ${l("targetType")}, ${l("targetId")}, ${l("targetLine")}, ${l("quantity")}, ${l("createdAt")}, ${l("kind")})
select f.tenant, f.source_type, f.source_id, f.source_line, f.target_type, f.target_id, f.target_line, f.quantity, coalesce(f.created_at, now()),
  case when f.source_line is null then 'lineage' else 'copy' end
from (
  select s.tenant, ${renamed(documents, "s.source_type")} as source_type, s.source_id, s.source_line,
    ${renamed(documents, "s.target_type")} as target_type, s.target_id, s.target_line, s.quantity, s.created_at
  from (
    ${query}
  ) s(${STORED_LINK_COLUMNS.join(", ")})
) f
where not (f.source_type = f.target_type and f.source_id = f.target_id)
  and f.source_type ~ '^[a-z][a-z0-9_-]{0,62}$' and length(f.source_id) between 1 and 200
  and not exists (
    select 1 from ${links} x
    where x.${l("tenant")} = f.tenant and x.${l("targetType")} = f.target_type and x.${l("targetId")} = f.target_id
      and x.${l("sourceType")} = f.source_type and x.${l("sourceId")} = f.source_id
      and (f.source_line is null or x.${l("sourceLine")} is not distinct from f.source_line)
  );`,
    )
    .join("\n");

  const released = types
    .filter((type) => type.cancel !== undefined && type.table !== undefined)
    .map(
      (type) => `
update ${links} x set ${l("releasedAt")} = now(), ${l("releaseReason")} = 'document cancelled'
from ${type.table ?? ""} d
where x.${l("targetType")} = ${sqlString(type.type)} and x.${l("releasedAt")} is null and d.${sqlIdent(type.id)}::text = x.${l("targetId")}
  and d.${sqlIdent(type.cancel?.column ?? "")}::text in (${(type.cancel?.values ?? []).map(sqlString).join(", ")});`,
    )
    .join("\n");

  const indented = copied
    .split("\n")
    .map((line) => (line === "" ? line : `  ${line}`))
    .join("\n");

  return `
-- Lineage the blocks kept in their own columns and in created_from relations.
-- The quantity check is off while it is copied: what was billed before was
-- billed, even where a line has shrunk since. One block, so a failure leaves
-- the check on.
do $$
begin
  alter table ${links} disable trigger ${check};${indented}
  alter table ${links} enable trigger ${check};
end;
$$;${released}
`;
}

/** Version 1 to 2: links get a kind, and the old lineage is copied. */
export function documentFlowUpgrade(
  ctx: BlockSqlContext,
  types: readonly LinkType[],
): string {
  const links = ctx.table("links");
  const kind = ctx.col("links", "kind");

  return `alter table ${links} add column if not exists ${kind} text not null default 'copy';
drop function if exists ${ctx.fn("get_document_lines")}(${ctx.idType}, text, text);
drop function if exists ${ctx.fn("link_documents")}(${ctx.idType}, text, text, text, text, jsonb);
${storedLineage(ctx, types)}`;
}
