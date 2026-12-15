# 1310: pg_jsonschema checks use draft-07 without format

- Status: accepted
- Date: 2026-12-08
- Summary: pg_jsonschema checks embed draft-07 without `format`, and the forms block declares draft-07 with patterns

## Context

`jsonb-schemas`, the `settings` block and the `forms` block check `jsonb`
values with pg_jsonschema. Until now they embedded the JSON Schema Zod 4 emits
by default, draft 2020-12, and the forms block declared 2020-12 too. Supabase
ships pg_jsonschema 0.3.3, which validates by draft-07 rules: it ignores
`prefixItems`, `unevaluatedProperties` and `dependentRequired` without an
error, also when `$schema` names 2020-12. On a local stack a 2020-12 strict
object and a `dependentRequired` rule accepted the values they should reject,
and a Zod tuple (`prefixItems` with `items: false`) rejected every non-empty
array, valid ones included.

`format` has the same problem in time rather than in dialect. 0.3.3 asserts
`email`, `uri` and `date-time` and ignores `uuid`; 0.3.4 asserts no format by
default. A check that relies on `format` changes meaning when the extension is
upgraded, and nothing tells the project.

## Decision

Every schema a pg_jsonschema check embeds is draft-07 (`src/sql/pg-jsonschema.ts`,
called by `jsonSchemaChecks` in `src/sql/shared.ts`). Standard Schemas convert
with the `draft-07` target; JSON Schema objects go through `toDraft07`, after
`unevaluatedProperties` and `unevaluatedItems` become `additionalProperties`
and `items` where no applicator sits next to them. A keyword draft-07 still has
no form for fails generation with the column and the keyword's path.

The checks leave `format` out and keep `pattern`. Zod emits a pattern next to
`z.email()`, `z.uuid()`, `z.iso.date()` and `z.iso.datetime()`, so those keep
their check; a format without a pattern is listed in a comment in the
generated migration as not checked. We drop the keyword rather than invent
patterns, because only some formats have an exact regular expression (`uuid`
does, `uri` and `email` do not), and a near match would reject or accept
values the TypeScript side treats differently.

The forms block declares draft-07 and gives `email`, `url` and `date` fields a
`pattern` (`FORM_FORMAT_PATTERNS`) that matches what `validateAnswers` checks.
Its schemas are also returned to clients, so they keep `format` as an
annotation. The forms module moves to version 3, whose upgrade step rewrites
stored 2020-12 version schemas in place.

## Alternatives considered

Rejecting 2020-12-only keywords without rewriting them: every Zod tuple would
fail generation, although draft-07 can express it. Keeping `format` and
documenting the 0.3.3 behavior: the check would loosen on the next extension
release with no change in the project. Adding patterns for every format:
there is no correct pattern for `uri`, and an approximate one would disagree
with the TypeScript validation.

## Consequences

Columns that used 2020-12 keywords are checked for real after the next
`upgrade` and migration, so rows written before may fail `validate
constraint`; the SQL modules page explains how to move the validation to a
later migration. A `z.url()` column is no longer checked by the database on
0.3.3; the generated migration says so. Revisit when Supabase ships a
pg_jsonschema that supports 2020-12 and pins format behavior.
