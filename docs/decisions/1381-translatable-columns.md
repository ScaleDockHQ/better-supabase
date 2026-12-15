# 1381: Translatable columns store one text per locale in jsonb

- Status: accepted
- Date: 2026-12-11
- Summary: Translatable columns store one text per locale in jsonb, read through a locale fallback chain, with a localized view column and search over every locale

## Context

Only `catalog` and `content` translate, each with its own translation table.
Belgian and DACH tenants need names, descriptions and templates in several
languages on any table an app owns. Odoo stores a translatable field as jsonb
keyed by language and falls back to the source language on read, and Payload
localizes fields with a flag. A separate translation table per entity needs a
join on every read and a second set of policies.

## Decision

An `appTables` column with `type: "jsonb"` and `translatable: true` stores an
object of text per BCP 47 tag, with an optional `locales` list. The check
`public.bsb_valid_translations` keeps the shape. `public.bsb_translate` reads
the locale, its parents, then the fallback and its parents, treats a blank text
as missing and uses the caller's locale (the `bsb.locale` setting or the
`Accept-Language` header) when none is passed. The table's `_view` adds
`<column>_localized`. `search` indexes every locale with
`public.bsb_translations_text`. `better-supabase` exports the same chain as
`translate` and `localeChain`, and `exportTranslations` and `importTranslations`
spread a value into `name:<locale>` columns.

The functions live in `public` next to the format validators and render only
when a table has a translatable column, so apps without one see no change.

## Alternatives considered

- A translation table per entity, as `catalog` has. It needs a join on every
  read, its own policies, and an id per translated field.
- A column per locale. Adding a language is a migration, and tenants differ in
  languages.
- Resolving the locale only in TypeScript. PostgREST reads and search would
  not see it, so the view column and the search text live in the database.

## Consequences

Adding a language needs no migration unless `locales` restricts it. The
default language is a config choice, not a per-row fact. Search covers all
languages in one `simple` index, with no per-language stemming. The schema-first
`@bsb` table tags and the Create designer do not know the key yet, and generated
validators type the column as `Json`; follow-up work can narrow them.
