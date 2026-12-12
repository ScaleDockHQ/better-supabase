import type { AppColumnConfig } from "../config/types/app-tables.ts";

import { sqlIdent, sqlString } from "../core/template.ts";

const SCHEMA = "public";

const LOCALE_PATTERN = "^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8})*$";

/**
 * The functions translatable columns use (ADR 1381), in `public` next to the
 * format validators: `bsb_valid_translations` for the check,
 * `bsb_translations_text` for search, `bsb_request_locale` for the caller's
 * locale and `bsb_translate` for the read with its fallback chain.
 */
export function translationFunctionsSql(): string {
  return `-- Translatable columns: one text per locale in a jsonb object (ADR 1381).
create or replace function ${SCHEMA}.bsb_valid_translations(value jsonb, locales text[] default null)
returns boolean
language sql
immutable
parallel safe
set search_path = ''
as $$
  select case
    when value is null then true
    when jsonb_typeof(value) <> 'object' then false
    else not exists (
      select 1 from jsonb_each(value) e
      where jsonb_typeof(e.value) <> 'string'
        or e.key !~ ${sqlString(LOCALE_PATTERN)}
        or (locales is not null and not exists (select 1 from unnest(locales) l where lower(l) = lower(e.key)))
    )
  end
$$;
revoke execute on function ${SCHEMA}.bsb_valid_translations(jsonb, text[]) from public, anon;
grant execute on function ${SCHEMA}.bsb_valid_translations(jsonb, text[]) to authenticated, service_role;

-- Every locale's text, joined in locale order, for the search column.
create or replace function ${SCHEMA}.bsb_translations_text(value jsonb)
returns text
language sql
immutable
parallel safe
set search_path = ''
as $$
  select case when jsonb_typeof(value) = 'object'
    then coalesce((select string_agg(e.value, ' ' order by e.key) from jsonb_each_text(value) e), '')
    else ''
  end
$$;
revoke execute on function ${SCHEMA}.bsb_translations_text(jsonb) from public, anon;
grant execute on function ${SCHEMA}.bsb_translations_text(jsonb) to authenticated, service_role;

-- The caller's locale: the bsb.locale setting when a transaction sets it,
-- otherwise the first tag of the Accept-Language header PostgREST passes.
create or replace function ${SCHEMA}.bsb_request_locale()
returns text
language sql
stable
set search_path = ''
as $$
  select coalesce(
    nullif(btrim(current_setting('bsb.locale', true)), ''),
    nullif(btrim(split_part(split_part(coalesce(nullif(current_setting('request.headers', true), '')::jsonb ->> 'accept-language', ''), ',', 1), ';', 1)), '')
  )
$$;
revoke execute on function ${SCHEMA}.bsb_request_locale() from public, anon;
grant execute on function ${SCHEMA}.bsb_request_locale() to authenticated, service_role;

-- The text for a locale: the tag, then its parents (nl-BE, nl), then the
-- fallback locale and its parents. A blank text counts as missing. The locale
-- is the caller's when it is null. Null when no locale of the chain has text.
create or replace function ${SCHEMA}.bsb_translate(value jsonb, locale text default null, fallback text default null)
returns text
language sql
stable
set search_path = ''
as $$
  with tags(pos, tag) as (
    select 1, coalesce(bsb_translate.locale, ${SCHEMA}.bsb_request_locale())
    union all
    select 2, bsb_translate.fallback
  ), chain(rank, tag) as (
    select t.pos * 100 + p.n,
      array_to_string((string_to_array(t.tag, '-'))[1:cardinality(string_to_array(t.tag, '-')) - p.n + 1], '-')
    from tags t
    cross join lateral generate_series(1, coalesce(cardinality(string_to_array(t.tag, '-')), 0)) p(n)
    where t.tag is not null
  )
  select e.value
  from chain c
  join jsonb_each_text(case when jsonb_typeof(bsb_translate.value) = 'object' then bsb_translate.value else '{}'::jsonb end) e
    on lower(e.key) = lower(c.tag)
  where btrim(e.value) <> ''
  order by c.rank
  limit 1
$$;
revoke execute on function ${SCHEMA}.bsb_translate(jsonb, text, text) from public, anon;
grant execute on function ${SCHEMA}.bsb_translate(jsonb, text, text) to authenticated, service_role;`;
}

/** The check conditions of a translatable column on the `ident` expression. */
export function translationConditions(
  column: AppColumnConfig,
  ident: string,
): string[] {
  if (column.translatable !== true) {
    return [];
  }

  const locales =
    column.locales === undefined
      ? ""
      : `, array[${column.locales.map((locale) => sqlString(locale)).join(", ")}]::text[]`;

  return [`${SCHEMA}.bsb_valid_translations(${ident}${locales})`];
}

/**
 * The view column that reads a translatable column for the caller's locale,
 * falling back to the column's default locale.
 */
export function localizedColumnSql(name: string, fallback: string): string {
  return `${SCHEMA}.bsb_translate(t.${sqlIdent(name)}, null, ${sqlString(fallback)}) as ${sqlIdent(`${name}_localized`)}`;
}

/** The expression the search column indexes for a translatable column. */
export function translationSearchText(name: string): string {
  return `${SCHEMA}.bsb_translations_text(${sqlIdent(name)})`;
}
