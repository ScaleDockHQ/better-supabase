import type { BlockSqlContext } from "../context.ts";
import type { ContentSql } from "./content-sql.ts";

import { sqlString } from "../../core/template.ts";
import { filterAny, listBody, listDeclare } from "../list-template.ts";
import { loadRecord, loadRecordUnguarded } from "../record-guard.ts";
import { fail, userGrant } from "../shared.ts";
import { contentSql, MAX_BODY, SLUG } from "./content-sql.ts";

/** The checks every write runs on the title, slug, summary, body and cover. */
function validate(q: ContentSql, tenant: string): string {
  const { invalid } = q;

  const cover = q.has("cover")
    ? q.attachments === undefined
      ? q.attachmentsInstalled
        ? ""
        : `
  if v_cover is not null then
    ${fail("CONTENT_MEDIA_UNSUPPORTED", "a cover image needs the attachments block", "0A000")}
  end if;`
      : `
  if v_cover is not null and not exists (
    select 1 from ${q.attachments.table("attachments")} a
    where a.${q.attachments.col("attachments", "id")} = v_cover and a.${q.attachments.col("attachments", "tenant")} = ${tenant}
  ) then
    ${invalid("the cover image is not an attachment of this organization")}
  end if;`
    : `
  if v_cover is not null then
    ${fail("CONTENT_MEDIA_UNSUPPORTED", "the entries table has no cover column", "0A000")}
  end if;`;

  return `if coalesce(length(v_title), 0) not between 1 and 300 then
    ${invalid("an entry needs a title of 1 to 300 characters")}
  end if;
  if v_slug is null or length(v_slug) > 200 or v_slug !~ ${sqlString(SLUG)} then
    ${invalid("a slug is lowercase letters and digits joined by dashes, with / between segments, at most 200 characters")}
  end if;
  if length(v_summary) > 2000 then
    ${invalid("a summary is at most 2000 characters")}
  end if;
  if jsonb_typeof(v_body) not in ('object', 'array') then
    ${invalid("an entry's body is a JSON object or array")}
  end if;
  if octet_length(v_body::text) > ${String(MAX_BODY)} then
    ${invalid(`an entry's body is at most ${String(MAX_BODY)} bytes of JSON`)}
  end if;${cover}`;
}

/** Fails when another entry of the organization has the slug. */
function slugFree(q: ContentSql, self: string): string {
  const { e, entries } = q;

  return `if exists (
    select 1 from ${entries} x
    where x.${e("tenant")} = v_row.${e("tenant")} and x.${e("type")} = v_row.${e("type")}
      and x.${e("locale")} = v_row.${e("locale")} and x.${e("slug")} = v_slug
      and x.${e("id")} is distinct from ${self}
  ) then
    ${fail("CONTENT_SLUG_TAKEN", "another entry of this type and locale has this slug", "23505")}
  end if;`;
}

/**
 * Records a version of an entry's content when versions is installed: an
 * automatic one, or a frozen one with `label`.
 */
export function contentSnapshot(
  q: ContentSql,
  row: string,
  label: string | undefined,
): string {
  if (q.versions === undefined) {
    return "";
  }

  const { e } = q;

  return `
  perform ${q.versions.fn("version_insert")}(${row}.${e("tenant")}, ${q.subject}, ${row}.${e("id")}::text,
    jsonb_build_object('title', ${row}.${e("title")}, 'slug', ${row}.${e("slug")}, 'summary', ${q.of(row, "summary")}, 'body', ${row}.${e("body")}, 'aiOrigin', ${q.origin.json(row)}),
    null, ${label === undefined ? "null" : sqlString(label)}, ${label === undefined ? "'auto'" : "'manual'"}, ${label === undefined ? "false" : "true"}, auth.uid());`;
}

function entryWrites(ctx: BlockSqlContext): string {
  const q = contentSql(ctx);
  const { fn, e, entries, invalid, forbidden, missing, json, has } = q;
  const origins = q.origin.writes;

  const load = (func: string): string =>
    loadRecord(
      `select * into v_row from ${entries} x where x.${e("id")} = ${func}.entry_id for update;`,
      missing,
      q.hidden("v_row"),
    );

  const clearApproval = has("approval")
    ? `\n    ${e("approval")} = case when x.${e("status")} = 'draft' then null else x.${e("approval")} end,`
    : "";

  // Under requireApproval only publishers change what is live or scheduled.
  const liveGuard = q.approval
    ? `
  if v_row.${e("status")} in ('scheduled', 'published') and not ${q.allowed(`v_row.${e("tenant")}`, q.publish)} then
    ${forbidden("only a publisher changes a scheduled or published entry")}
  end if;`
    : "";

  return `-- An entry the caller writes: attrs is { type, locale, slug, title, summary,
-- body, coverAttachmentId, translationOf, aiOrigin }. It starts as a draft.
-- translationOf names an entry of the same type whose translation group it
-- joins; aiOrigin { model, generatedAt, reviewed } says a model wrote it.
create or replace function ${fn("create_content_entry")}(tenant ${ctx.idType}, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${entries};
  v_source ${entries};
  v_type text := create_content_entry.attrs ->> 'type';
  v_locale text := coalesce(nullif(create_content_entry.attrs ->> 'locale', ''), ${q.defaultLocale});
  v_slug text := lower(trim(create_content_entry.attrs ->> 'slug'));
  v_title text := trim(create_content_entry.attrs ->> 'title');
  v_summary text := nullif(trim(create_content_entry.attrs ->> 'summary'), '');
  v_body jsonb := coalesce(create_content_entry.attrs -> 'body', '{}'::jsonb);
  v_cover uuid := nullif(create_content_entry.attrs ->> 'coverAttachmentId', '')::uuid;
  v_group uuid := gen_random_uuid();${q.origin.declare}
begin
  if not ${q.allowed("create_content_entry.tenant", q.write)} then
    ${forbidden("not allowed to write content")}
  end if;
  if jsonb_typeof(create_content_entry.attrs) is distinct from 'object' then
    ${invalid("attrs must be an object")}
  end if;
  if v_type is null or not (v_type = any (${q.types})) then
    ${invalid("the type is not one of options.types")}
  end if;
  -- BCP 47 tags compare without case (RFC 5646 2.1.1); the entry keeps the
  -- spelling of options.locales.
  v_locale := (select l from unnest(${q.locales}) l where lower(l) = lower(v_locale) limit 1);
  if v_locale is null then
    ${invalid("the locale is not one of options.locales")}
  end if;
  ${validate(q, "create_content_entry.tenant")}${q.origin.assign({ attrs: "create_content_entry.attrs", old: "v_row", changed: "false" })}
  if nullif(create_content_entry.attrs ->> 'translationOf', '') is not null then
    ${loadRecordUnguarded(
      `select * into v_source from ${entries} x
    where x.${e("id")} = (create_content_entry.attrs ->> 'translationOf')::uuid
      and x.${e("tenant")} = create_content_entry.tenant;`,
      missing,
      "organization argument",
      4,
    )}
    if v_source.${e("type")} <> ${q.cast("type", "v_type", "null")} then
      ${invalid("a translation has the type of the entry it translates")}
    end if;
    v_group := v_source.${e("translationGroup")};
    if exists (
      select 1 from ${entries} x
      where x.${e("tenant")} = create_content_entry.tenant and x.${e("translationGroup")} = v_group and x.${e("locale")} = ${q.cast("locale", "v_locale", "null")}
    ) then
      ${fail("CONTENT_TRANSLATION_EXISTS", "the entry already has a translation in this locale", "23505")}
    end if;
  end if;
  v_row.${e("tenant")} := create_content_entry.tenant;
  v_row.${e("type")} := ${q.cast("type", "v_type")};
  v_row.${e("locale")} := ${q.cast("locale", "v_locale")};
  ${slugFree(q, "null::uuid")}
  insert into ${entries} (${e("tenant")}, ${e("type")}, ${e("locale")}, ${e("slug")}, ${e("title")}, ${has("summary") ? `${e("summary")}, ` : ""}${e("body")}${has("cover") ? `, ${e("cover")}` : ""}, ${e("translationGroup")}, ${e("author")}${has("createdBy") ? `, ${e("createdBy")}` : ""}${origins.map(([column]) => `, ${column}`).join("")})
  values (create_content_entry.tenant, ${q.cast("type", "v_type")}, ${q.cast("locale", "v_locale")}, v_slug, v_title, ${has("summary") ? "v_summary, " : ""}v_body${has("cover") ? ", v_cover" : ""}, v_group, auth.uid()${has("createdBy") ? ", auth.uid()" : ""}${origins.map(([, value]) => `, ${value}`).join("")})
  returning * into v_row;
  ${q.record("content_entry.created", "v_row", false)}
  return ${json("v_row")};
end;
$$;
${userGrant(`${fn("create_content_entry")}(${ctx.idType}, jsonb)`)}

-- Changes an entry's slug, title, summary, body, cover or AI origin. A change to
-- a draft withdraws its pending publish request, so the approver sees what goes
-- live. New text drops the review of generated text.
create or replace function ${fn("update_content_entry")}(entry_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${entries};
  v_slug text;
  v_title text;
  v_summary text;
  v_body jsonb;
  v_cover uuid;${q.origin.declare}
begin
  ${load("update_content_entry")}
  if not ${q.allowed(`v_row.${e("tenant")}`, q.write)} then
    ${forbidden("not allowed to write content")}
  end if;${liveGuard}
  if jsonb_typeof(update_content_entry.attrs) is distinct from 'object' then
    ${invalid("attrs must be an object")}
  end if;
  v_slug := case when update_content_entry.attrs ? 'slug' then lower(trim(update_content_entry.attrs ->> 'slug')) else v_row.${e("slug")} end;
  v_title := case when update_content_entry.attrs ? 'title' then trim(update_content_entry.attrs ->> 'title') else v_row.${e("title")} end;
  v_summary := case when update_content_entry.attrs ? 'summary' then nullif(trim(update_content_entry.attrs ->> 'summary'), '') else ${q.of("v_row", "summary")} end;
  v_body := case when update_content_entry.attrs ? 'body' then coalesce(update_content_entry.attrs -> 'body', '{}'::jsonb) else v_row.${e("body")} end;
  v_cover := case when update_content_entry.attrs ? 'coverAttachmentId' then nullif(update_content_entry.attrs ->> 'coverAttachmentId', '')::uuid else ${q.of("v_row", "cover")} end;
  ${validate(q, `v_row.${e("tenant")}`)}${q.origin.assign({
    attrs: "update_content_entry.attrs",
    old: "v_row",
    changed: `v_title is distinct from v_row.${e("title")} or v_summary is distinct from ${q.of("v_row", "summary")} or v_body is distinct from v_row.${e("body")}`,
  })}
  ${slugFree(q, `v_row.${e("id")}`)}${q.withdraw("v_row")}
  update ${entries} x set
    ${e("slug")} = v_slug,
    ${e("title")} = v_title,${has("summary") ? `\n    ${e("summary")} = v_summary,` : ""}
    ${e("body")} = v_body,${has("cover") ? `\n    ${e("cover")} = v_cover,` : ""}${origins.map(([column, value]) => `\n    ${column} = ${value},`).join("")}${clearApproval}
    ${e("updatedAt")} = now()
  where x.${e("id")} = v_row.${e("id")}
  returning * into v_row;${contentSnapshot(q, "v_row", undefined)}
  ${q.record("content_entry.updated", "v_row", false)}
  return ${json("v_row")};
end;
$$;
${userGrant(`${fn("update_content_entry")}(uuid, jsonb)`)}

-- Takes an entry down: archived entries leave the public reads. A draft needs
-- the write permission; a scheduled or published entry needs publish.
create or replace function ${fn("archive_content_entry")}(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${entries};
begin
  ${load("archive_content_entry")}
  if not ${q.allowed(`v_row.${e("tenant")}`, q.write)}
    or (v_row.${e("status")} in ('scheduled', 'published') and not ${q.allowed(`v_row.${e("tenant")}`, q.publish)}) then
    ${forbidden("not allowed to archive this entry")}
  end if;
  if v_row.${e("status")} = 'archived' then
    return ${json("v_row")};
  end if;${q.withdraw("v_row")}
  update ${entries} x set
    ${e("status")} = ${q.cast("status", "'archived'")},
    ${e("publishAt")} = null,${clearApproval}
    ${e("updatedAt")} = now()
  where x.${e("id")} = v_row.${e("id")}
  returning * into v_row;
  ${q.record("content_entry.archived", "v_row", "archived a content entry")}
  return ${json("v_row")};
end;
$$;
${userGrant(`${fn("archive_content_entry")}(uuid)`)}

-- Brings an archived entry back as a draft; publishing it again is a separate
-- step with its own permission.
create or replace function ${fn("restore_content_entry")}(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${entries};
begin
  ${load("restore_content_entry")}
  if not ${q.allowed(`v_row.${e("tenant")}`, q.write)} then
    ${forbidden("not allowed to restore this entry")}
  end if;
  if v_row.${e("status")} <> 'archived' then
    return ${json("v_row")};
  end if;
  update ${entries} x set
    ${e("status")} = ${q.cast("status", "'draft'")},
    ${e("updatedAt")} = now()
  where x.${e("id")} = v_row.${e("id")}
  returning * into v_row;
  ${q.record("content_entry.restored", "v_row", "restored a content entry")}
  return ${json("v_row")};
end;
$$;
${userGrant(`${fn("restore_content_entry")}(uuid)`)}
`;
}

function entryReads(ctx: BlockSqlContext): string {
  const q = contentSql(ctx);
  const { fn, e, entries, json } = q;

  const list = {
    name: "list_content_entries",
    from: entries,
    alias: "x",
    where: [
      `x.${e("tenant")} = list_content_entries.tenant`,
      filterAny("type", `x.${e("type")}::text`),
      filterAny("locale", `x.${e("locale")}::text`),
      filterAny("status", `x.${e("status")}::text`),
      filterAny("translationGroupId", `x.${e("translationGroup")}`, "uuid"),
      `(v_search is null or x.${e("title")} ilike v_search or x.${e("slug")} ilike v_search)`,
    ],
    keys: [
      { expr: `x.${e("updatedAt")}`, dir: "desc", type: "timestamptz" },
      { expr: `x.${e("id")}`, dir: "asc", type: "uuid" },
    ],
    sorts: {
      updatedAt: [
        { expr: `x.${e("updatedAt")}`, dir: "desc", type: "timestamptz" },
        { expr: `x.${e("id")}`, dir: "asc", type: "uuid" },
      ],
      title: [
        { expr: `x.${e("title")}`, dir: "asc", type: "text" },
        { expr: `x.${e("id")}`, dir: "asc", type: "uuid" },
      ],
      createdAt: [
        { expr: `x.${e("createdAt")}`, dir: "desc", type: "timestamptz" },
        { expr: `x.${e("id")}`, dir: "asc", type: "uuid" },
      ],
      publishedAt: [
        {
          expr: `coalesce(x.${e("publishedAt")}, '-infinity'::timestamptz)`,
          dir: "desc",
          type: "timestamptz",
        },
        { expr: `x.${e("id")}`, dir: "asc", type: "uuid" },
      ],
    },
    facets: {
      type: `x.${e("type")}`,
      locale: `x.${e("locale")}`,
      status: `x.${e("status")}`,
    },
    rowJson: json("x"),
    invalid: q.invalid,
  } as const;

  return `-- One entry with its translations, or null when there is none the caller reads.
create or replace function ${fn("get_content_entry")}(entry_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row ${entries};
begin
  select * into v_row from ${entries} x where x.${e("id")} = get_content_entry.entry_id;
  if not found or not ${q.allowed(`v_row.${e("tenant")}`, q.read)} then
    return null;
  end if;
  return ${json("v_row")} || jsonb_build_object('translations', (
    select coalesce(jsonb_agg(jsonb_build_object('id', t.${e("id")}, 'locale', t.${e("locale")}, 'slug', t.${e("slug")}, 'status', t.${e("status")}) order by t.${e("locale")}), '[]'::jsonb)
    from ${entries} t
    where t.${e("tenant")} = v_row.${e("tenant")} and t.${e("translationGroup")} = v_row.${e("translationGroup")} and t.${e("id")} <> v_row.${e("id")}
  ));
end;
$$;
${userGrant(`${fn("get_content_entry")}(uuid)`)}

-- The organization's entries, latest change first. filters is { type, locale,
-- status, translationGroupId (each a value or a list of them), search, sort,
-- direction, facet, count, limit (default 50, cap 200), after, paged,
-- total, totalCap } (ADR 0749).
create or replace function ${fn("list_content_entries")}(tenant ${ctx.idType}, filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_content_entries.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\\', '\\\\'), '%', '\\%'), '_', '\\_') || '%' end;
  ${listDeclare(list)}
begin
  if not ${q.allowed("list_content_entries.tenant", q.read)} then
    ${q.forbidden("not allowed to read content")}
  end if;
  ${listBody(list)}
end;
$$;
${userGrant(`${fn("list_content_entries")}(${ctx.idType}, jsonb)`)}
`;
}

export function contentFunctions(ctx: BlockSqlContext): string {
  return `${entryWrites(ctx)}
${entryReads(ctx)}`;
}
