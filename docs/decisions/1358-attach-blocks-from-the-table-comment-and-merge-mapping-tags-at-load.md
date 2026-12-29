# 1358: Attach blocks from the table comment, and merge mapping tags when the config loads

- Status: accepted
- Date: 2026-12-11
- Summary: An `on=<block>` table tag holds a block's per-type entry, and mapping tags merge into the resolved config when it loads
- Amends: 0102, 1190

## Context

A block that works on records takes `blocks.<block>.on.<type>`: the record
types it reaches, with per-type settings such as the attachments bucket, MIME
types and permission keys. Those settings describe one table, but they live in
the config, far from the table, and a large project repeats them for every
block. ADR 0102 moved per-table features into `@bsb` table comments, and the
`subject` tag's `blocks=` argument binds a block to a type, but only with an
empty entry.

ADR 1190 maps a block's table onto an app table with `block-table` and `column`
tags. Those tags were merged into the module map of the SQL layout only. The
record type registry, which the resolved config builds when it loads, still
pointed a block's type at the block's default table. Blocks that reach another
block's table through the registry (approvals, search, relations, the data
lifecycle) then rendered the default table, so a tag did not render the same
SQL as the config entry it replaces.

## Decision

- A table comment takes one `on=<block>` tag per block. It adds the table's
  record type to the block's `on` with the tag's arguments as the entry. The
  record type is the one the registry holds for the table, or `type=<name>`,
  which makes the tagged table the entry's table for a type the registry does
  not hold. Keys are kebab-case versions of the entry keys; a bare key is
  `true`, a list takes commas and an object one `key.<name>=value` per name.
- Only keys whose type is declared are read: the base keys of every `on` entry
  (`id`, `id-type`, `tenant`, `permission`, `cascade`) in `src/sql/on-tag.ts`,
  and per block in `BLOCK_ON_KEYS`. The attachments block declares its keys,
  and the table is typed against the list the module reads (`ON_KEYS`), so the
  two cannot drift. Another block's own keys stay in the config until the block
  declares them. A tag with an unknown key, an uninstalled block, no record type
  or a `type=` of another table is ignored, and doctor BS703 reports it.
- The tag sits below the config: a config entry for the same block and type
  wins. A bare tag on a block whose `on` is a list appends to the list, so the
  rendered SQL does not change shape. The tag binds the block's default
  instance and its resolved config.
- `withSchemaTags` merges the mapping tags into the resolved config's blocks
  and default instances first, and rebuilds the record types the blocks
  register from the merged blocks. Every reader of the config, and the other
  tags that look a table's type up, then see a tagged table as they see a
  config entry. Reading column tags needs the SQL parser, so config loading
  imports the reader on demand, only when a schema file holds a `block-table`
  tag. The layout and doctor merges stay; merging a second time changes
  nothing, because the merged entries now read as config entries.

## Alternatives considered

- A tag per block feature, such as `attachments bucket=...`: every block would
  need its own tag name, and the `history` and `lifecycle` tags already show
  how that grows. One `on=` tag reuses the config's own keys.
- Guessing value types from the text (a comma means a list): a value with a
  comma in it would change type silently. Declared keys fail loudly instead.
- Merging mapping tags into the layout of each consumer: the registry is built
  once from the resolved config, and every consumer added later would need the
  same fix.

## Consequences

A project can keep a block's per-type settings next to the table, and a mapped
table now renders the same SQL in every block whether the mapping comes from a
tag or from the config. Projects that mapped tables only by tag get the right
tables in approvals, search and the other registry readers on the next
`upgrade`. A block whose `on` was unset reaches every record type; its first
`on=` tag narrows it to the tagged types, as the `subject` tag's `blocks=`
already did. Projects with a `block-table` tag parse their schema files when
the config loads, which the parse cache keeps short after the first run.

## Addendum: `on=pipelines` replaces the `lifecycle` tag

- The pipelines block declares its keys (`ON_KEYS` in
  `src/sql/modules/pipelines-bindings.ts`), so `on=pipelines` holds `stage`,
  `pipeline`, `entered-at`, `amount`, `currency`, `probability`, `owner`,
  `scope`, `variant` and `categories.<name>`. `status`, `stages` and `brands`
  nest deeper than a tag argument, so an entry with one of them stays in the
  config.
- The `lifecycle` tag is removed. It could not hold `categories`, which the
  block requires, so the SQL render failed on every table that used it. Two
  tags for one binding would also be the growth this ADR argues against.
- Nothing reads a `lifecycle` tag that is left. Doctor BS703 and
  `table <name> enable lifecycle` name the replacement.
