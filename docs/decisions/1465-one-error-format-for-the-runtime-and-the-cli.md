# 1465: Explain runtime and CLI errors with one format, and publish a schema for each command's data

- Status: accepted; supersedes the error document of 0290
- Date: 2026-12-26
- Summary: `SerializedError` in core is the one shape that explains a failure (dotted code, severity, cause, fix, next steps, docs URL, retry and action flags). `better-supabase/errors` builds it from a `DbError`, `cli-result.json` carries it, and every CLI command has a generated JSON Schema for its `data`.

## Context

The two halves of the package described failures differently. A CLI error had a
reason, next steps, a docs URL and two flags, and no cause or fix. A runtime
`DbError` had a kind and the raw Postgres fields, and nothing that said what a
missing grant looks like next to a refusing policy, or whether a retry helps.
An agent that met both had to learn two shapes, and the advice lived in prose.

The CLI's error document also mixed two things in `data`: details of the error
(the unknown flag, the missing inputs, the consent digest) and what the failed
command had done so far. The `data` of a result had no schema at all, so a
caller learned its shape by running the command.

## Decision

- **One type.** `src/core/serialized-error.ts` defines `SerializedError`: `code`,
  `severity`, `message`, `why`, `fix`, `next`, `docsUrl`, `retryable`,
  `userActionRequired` and `meta`. It is plain data and types only.
- **Codes.** A code is a domain and a name in upper case: `DB.CONFLICT` for the
  `conflict` kind, `CLI.CONFIG_NOT_FOUND` for the `config_not_found` code. Each
  is derived from the existing name, so both directions are one rule and no
  second list can drift. A finer cause (the SQLSTATE, a grant against a policy)
  goes in `meta`, because it is a detail of the same code.
- **Runtime.** `serializeError(error)` lives in its own subpath,
  `better-supabase/errors`. `DbError` keeps its shape, and no other
  entry imports the guidance text. The guidance is a record over `DbErrorKind`,
  so a kind without guidance is a type error, plus a map of the SQLSTATE and
  PostgREST codes where the kind's advice is too general.
- **What a browser may see.** By default it holds the code, a fixed
  message, the docs URL and the flags. `expose: true` adds the cause, the fix,
  the next commands and the names of database objects, for logs and
  development. The raw Postgres message and `details` are never copied, with or
  without the option: they can hold row values.
- **Problem documents.** `problemResponse` is unchanged. An app opts in with
  `format: explainProblem()`, which adds the docs URL and the flags, and takes
  the same `expose` option.
- **CLI.** The error document of `cli-result.json` is
  `{ $schema, status, error, data? }`: `error` is a `SerializedError`, the details of
  the error are in `error.meta`, and `data` is only what the command returned.
  Exit codes and the split between stdout and stderr are those of 0290.
- **Data schemas.** `src/cli/results` holds a valibot schema per command path.
  `pnpm regen cli-data` renders them to `schemas/cli-data/<command>.json`,
  and `--help --json` gives each command's URL in `data`. A command whose data
  already had a published schema links to that file.
- **Names.** `serializeError` and `SerializedError` are what `serialize-error`,
  pino and Redux Toolkit call the same thing, and `errors` is the usual name
  for the subpath. Files under `schemas/` have no version in their name:
  `config-v1.json` is `config.json`, and so on for all of them. The package
  version pins a schema already, as in
  `unpkg.com/better-supabase@<version>/schemas/config.json`. A document that is
  read back later, such as a snapshot, keeps its own `version` field. The CLI
  also names a migration `<stamp>_<kind>_<hash>.sql`, without the `v2-` tag of 1213. It still finds a migration by its tagged name.
- **How the schemas stay true.** The CLI publishes each answer on the
  `better-supabase:result` diagnostics channel. A test setup file listens and
  checks every answer that any unit test gets against the published file, and
  the schemas refuse unknown fields. A command path without a schema fails a
  test.

## Alternatives considered

- **Add `why` and `fix` to `DbError`.** Rejected because every client bundle
  would carry the text, and a serialized error would send advice about grants
  to the browser.
- **Look the guidance up by a separate error code per cause** (for example
  `DB.GRANT_MISSING`). Rejected because a caller that switches on `kind` today
  would need a second list, and new causes would add codes.
- **Keep the old document and add the new fields next to the old ones.** Rejected
  because `reason` and `code`, and the two meanings of `data`, would stay side
  by side.
- **Write the data schemas by hand.** Rejected because five hand-written ones
  already covered only part of the listings, and nothing compared the rest with
  real output.
- **Derive the schemas from the TypeScript types of each command.** Rejected
  because most `data` literals have no named type, and a type cannot refuse a
  field that a test never declared.

## Consequences

Scripts that read `reason`, `message` or `data` of a CLI error document change
to `error.code`, `error.message` and `error.meta`. The skills and the docs say
how. The result and error contract is shared with other CLIs through the repo
standard, which still names the versioned file: that text, and those CLIs, move in
their own change.

A change to a command's `data` now needs an edit in `src/cli/results` and a
regenerated file. The runtime text is one more thing to keep correct, so a new
`DbErrorKind` needs a guidance entry before it compiles. `retryable` says that
the same call can succeed later. It does not say that repeating a write is
safe.
