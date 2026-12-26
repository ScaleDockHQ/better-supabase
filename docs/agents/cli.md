# CLI

ADR 0042 has the design. These are the conventions a change to `src/cli`
has to keep.

## Adding or changing a command

- The command's name, description, group, docs link, examples and `effects`
  live in `COMMANDS` (`src/cli/core/manifest.ts`). The module's `meta` comes
  from `commandMeta(name)`, never a literal; `tests/cli/help.test.ts` checks
  that the two agree.
- Register the loader in `src/cli/builtin-commands.ts` as a dynamic import.
  The bundle test fails when the startup chunk includes a `commands/*`
  module, so never import a command module from `core`, `run.ts` or another
  command's top level for its values; move shared lists to a small module
  (`names.ts`, `preset/`) instead.
- Top-level names in `RESERVED_NAMES` (`login`, `whoami`, `deploy` and the
  rest) stay free for cloud commands.
- Every command returns a `CommandResult` with `data` for `--json`. Text goes
  in `output`; under `--json` it moves to stderr. Never write to
  `process.stdout` from a command.
- The shape of `data` is a valibot schema in `src/cli/results/`, listed by
  command path in `COMMAND_DATA`. Run `pnpm regen cli-data` after a change to
  write `schemas/cli-data/<command>-v1.json`, which `--help --json` links to.
  Add an optional field freely; removing or changing one raises the file's
  version. A command without an entry fails `data-schemas.test.ts`, and
  `tests/setup/cli-data.ts` checks every answer that any unit test gets from
  `run()`, so cover each shape of `data` with a test that goes through it.
- Errors are `CliError`s with a code from `CLI_ERROR_CODES`. A new code needs a
  heading on `cli/errors.mdx`, an entry in `cli-result-v3.json` and a severity,
  cause and fix in `core/error-guidance.ts`; the types and the schema test check
  all three.
- A command that writes files builds a `FilePlan` and calls `applyPlan`, which
  gives it `--dry-run`, `--check` and `--force` for free. Take the flags from
  `PLAN_ARGS`.

## Flags

- One meaning per flag across commands: `--out <file>` (with `-` for
  stdout), `--out <dir>`, `--format` for the renderer only, `--only` and
  `--ignore` to narrow what runs, `--force` only to overwrite, `--fail-on`
  for a severity. The table on `cli/index.mdx` is the reference.
- Global flags live in `GLOBAL_ARGS`. A command flag that shares a global name
  is a bug (`skills install --agent` became `--for` for that reason).
- Removing or renaming a flag adds an entry to `src/cli/core/removed.ts`,
  which exits 2 and names the replacement, and a codemod rule when scripts
  call the old form. There are no aliases (ADR 0245).
- A flag with a fixed set of values gets a `valueHint` like `auto|yes|no`, or a
  `completions` hook on `defineCliCommand` for values from code (block
  names, presets, rule codes). Completion reads both.

## Agent mode

- Prompt only through `ctx.io.prompts`, which is unset in CI, in agent mode
  and under `--json` or `--yes`. When it is unset and the answer has no
  default, throw `CliError("input_required", ...)` with `missing` and
  `choices`; `run()` adds the `next` command.
- Destructive work calls `ctx.requireConsent({ effect, detail })` before it
  starts. The detail leaves out the bin name, so the token is the same for
  `bsb` and `better-supabase`.
- Text meant to be copied (`next` commands, docs, skills, file headers) says
  `better-supabase`, never `bsb`.

## Generated record types

`gen` writes `records/<type>.ts` next to the main module
(`src/cli/gen/records.ts`) when `gen.records` is on and a block with a
`record` binding is installed. The files are framework-neutral: the app
passes the record type to `bsb.record`, `createRecordProvider` or
`recordQueries`. They are ignored by oxlint and oxfmt
(`**/lib/supabase/records/**`), so
keep them valid without the formatter: no `object` parameters and no aliased
methods, which the examples' typecheck catches. After a change, run
`pnpm build` in the package and `pnpm exec better-supabase gen` in
`apps/examples/nextjs`, the one example with record binding blocks.

## gen api

`gen api` (`src/cli/gen/entity-api*.ts`, ADR 1333) writes routes, an OpenAPI
document and MCP tools from `entities.<key>.api` in block manifests, read
through the preset catalog, so run `pnpm regen catalog` after changing a
declaration. Routes and tools use the `editable` file policy: the
`// @bsb-hash` covers the code with formatting stripped, and an edited file is
kept without a conflict. A new framework is one more `EntityApiEmitter`.
Try a change with `node ../../../packages/better-supabase/src/cli/bin.ts gen
api` in `apps/examples/nextjs`, then format and typecheck the app.

## The render cache

`gen` and `upgrade` keep module renders in `node_modules/.cache/better-supabase`,
salted with `VERSION` and `generatorHash()`, which hashes all of `dist` (or
`src` from a checkout). Keep the hashed root that wide: the built CLI loads the
generator from `better-supabase/sql` at the root of `dist`, and renders read
the preset catalog, so a narrower root serves stale SQL after a library change
(EX-1115). `gen --check` finds leftovers through the manifest and through
files with gen's header in the folders it writes; another command's output
needs its own header.

## Content mapper

`src/mapper` is the TypeScript 7.1 content mapper (ADR 0097). It reuses gen's
config loading, snapshot and `cachedTypesModule`, and imports no command
module beyond `getSnapshot`, so keep it free of citty; the bundle test
tracks its startup as `content mapper (startup)`. It must never throw: a
failure becomes a BS603 to BS606 diagnostic in the transform result. Every
path in `watchedFiles` is absolute and real (`realPath`); a relative or
symlinked path fails with TS18093 or never fires. Files mode output must stay
byte-identical, which `tests/cli/gen` checks. Try a change end to end with
`pnpm build`, then `pnpm --filter @better-supabase/types-ts71 typecheck:matrix`;
`tsc --watch --runExternalCode` in `tests/types/ts-7.1` shows the reload.

## Docs

- Each command's docs section has a `Side effects:` line, or a
  `| command | effects |` table row for a section several commands share,
  with the text help prints from `effects`. `tests/cli/docs-drift.test.ts`
  checks it, every flag both ways, and the error codes.
- Regenerate the help snapshot with
  `pnpm --filter better-supabase exec vitest run tests/cli/help.test.ts -u`
  and read the diff.
