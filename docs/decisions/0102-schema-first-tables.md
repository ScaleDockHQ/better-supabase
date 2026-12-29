# 0102: Tables are user-owned SQL; features are `@bsb` tags

- Status: accepted
- Date: 2026-10-25
- Summary: Tables are user-owned SQL; per-table features are `@bsb` tags; block SQL defaults to `supabase/schemas`

## Context

`appTables`, `records` and the per-table config keys render tables into hashed
`900_better_supabase_*` files, and intent is read back with regexes. Supabase's declarative
schemas (`db schema declarative sync`, pg-delta) compare catalog facts and ignore file names, so a
user-owned file for each table fits the platform better than generated tables.

## Decision

- Tables live in `supabase/schemas/<schema>/tables/<name>.sql` in pg-delta's export layout. After
  `better-supabase migrate schema-first` writes them once, the user owns them.
- Per-table features are `@bsb` tags in the table comment, for example
  `comment on table invoices is 'Invoices. @bsb subject title=number; realtime; audit'`. Free text
  and tags coexist; only the tag block is parsed. Tags replace `realtime.tables`, `expose`, `json`,
  `vectorSearch`, the audit table lists, `subjects`, `records`, `encrypted`, `events` and
  `auditReads`.
- Column formats become domains (`bsb.email`). Rollups and lookups become `security_invoker` views.
- Block files stay generated and hashed. Statements on user tables keep the `bsb_` prefix. Where
  the files go is amended below.
- `gen` reads tags from the catalog. `appTables` and `records` are removed (breaking), and
  `migrate schema-first` rewrites a config into SQL plus tags.

## Alternatives considered

- Security labels instead of comments: comments are visible in every tool, and tags coexist with
  free text.
- Keep generating tables: the user can't own them and tools that read the schema see two truths.

## Consequences

A breaking release with a migration guide, a codemod and a changeset.

## Addendum: tag formats `gen` reads

- `subject`, `realtime` and `vector-search` keep their arguments from the config keys they replace.
- `json` takes `column=Type` pairs, or `column=import:module#Name`; `encrypted` takes `column=type`
  pairs (a bare column is text); `events` takes `on` and `include` as comma lists.
- `audit` and `expose` change the table's SQL only (the audit trigger and the grants live in the
  table's own file, and `table enable` writes them), so `gen` reads nothing from them.
  `audit-reads` sets `auditReads` on the table's subject, `history` binds the `field-history`
  block (both need a `subject` tag). A `lifecycle` tag bound the `pipelines` block until ADR 1358's
  addendum retired it.
- A key the config sets itself wins over a tag, so a project moves one table at a time.

## Addendum: the SQL modules read tags too

- `loadConfig` reads the `@bsb` comments in the declarative schema files and adds `subject`,
  `realtime`, `vector-search` and `json` entries to the resolved config, so `upgrade`, `gen` and
  doctor see one config. `appTables` gets no table of its own from tags, only the `encrypted`, `lookup`,
  `server` and `events` settings of tables in `public`: the tables' SQL is already in the files.
- `subject` takes `type`, `id`, `id-type`, `tenant` (`false` for none), `title`, `url`, `scope`,
  `cascade`, `deleted-at`, `search` (bare), `search-title`, `search-body`, `search-description`,
  `search-exclude`, `rank`, `rank-group`, `versions` (comma list), `versions-auto=false` and
  `can-<action>=<permission>`. Subjects that need `search.from`, `search.watch` or row grants stay in
  `subjects`.
- Dropping `tables` removes the `appTables.set` bulk action, because the bulk module adds it only
  for a config with app tables.
- `server` lists the columns signed-in users can't read (the column grants already exclude them),
  so `gen` types them as not selectable.

## Addendum: stage 3 removes `tables` and `records`

- The grouped config has no `tables` key and `records` is `subjects` (0.28). Config loading refuses
  both with a message that names the replacement; only `migrate schema-first` reads them.
- Create keeps `appTables` inside its design format and `create/lite`, so the cloud app is
  unchanged. `init --preset` and `add --preset` render the design's tables to SQL files with
  `policy: "create"`, so a table file you edited is kept.
- The preset breaking-change report goes with the config key: `db diff` plans renames and reports
  data loss from the SQL files.

## Addendum: format domains and views in the files

- A column with a `format` that carries a pattern or bounds takes `bsb.<format>` as its type
  (`bsb.email`, `bsb.url`, `bsb.rating`, `bsb.percent`; the other column types add a suffix, such as
  `bsb.rating_bigint`). `bsb/schema.sql` and `bsb/domains/<name>.sql` hold them, owned by the user.
  `phone`, `long_text`, `color` and `currency` have nothing to check and keep their type.
- A column with its own `min`, `max` or `options`, or an encrypted one, keeps the inline check.
- Rollups and lookups stay `security_invoker` views, one file each under `public/views`.
- `gen` needs no change: typegen resolves a domain column to its base type.

## Amendment (2026-10-28): where block SQL lives

The decision above said block files live in `_better_supabase/`. The code never did that by
default: `sql.dir` defaults to `supabase/schemas` and `sql.prefix` to `900_better_supabase`, so a
block file is `supabase/schemas/900_better_supabase_<nn>_<module>.sql`, next to the user's own
schema folders. The `900_` prefix sorts it after them, which is what declarative schemas need.

`supabase/schemas/_better_supabase/` is one `sql.dir` choice. The repo fixture (the Next.js
example's config) sets it to keep the fixture's block files apart from its hand-written schemas.

The default stays as it is. Moving it would move every app's files and give `db diff` a rename of
every block file to plan.
