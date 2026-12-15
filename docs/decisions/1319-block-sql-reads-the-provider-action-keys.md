# 1319: Block SQL reads the provider's action keys for every action

- Status: accepted
- Date: 2026-12-08
- Summary: Block SQL reads every action key through the module context, so the provider's `actionKeys` reach each check and BS251 lists key changes before gen

## Context

An authorization provider names the permission key of a block action in
`actionKeys.blocks.<instance>.<action>`, so the config does not repeat it. The
module context resolved a key as the config's entry, then the provider's, then
the block's fallback, through `permissionKey`. But 48 call sites in 22 modules
read `ctx.config.permissions[action]` themselves: actions that fall back to
another action's key (teams `create` to the manage key) and actions whose check
is on only when the app names a key (employees `contractsWrite`). Those sites
skipped the provider's keys, while the generated TypeScript, the permission
catalog and `config actions` listed the provider's key. Doctor's BS427 then
told apps to remove config entries that the SQL still read.

## Decision

The module context no longer exposes `permissions` on `ctx.config`: its type is
`BlockSqlConfig`, which omits the field, and the runtime object drops it. A
module reads a key through `permissionKey`, `permission` or the new `namedKey`,
which returns the config's key, then the provider's, or `undefined`. The order
is the app's key, then the provider's key, then the module's fallback.

`quotes.decide`, `invoices.overrideCredit` and `approvals.platform` join
`OPTIONAL_MODULE_PERMISSIONS`, so every action read through `namedKey` is
listed with the key the SQL checks.

Doctor's BS251 compares the installed block files (or the latest module
migration) with the render and lists each function or policy whose checked
keys change, with the old and the new keys, before `upgrade` or `gen` writes
them. It reads files only, so it works without a database. BS427 keeps the
render probe as the judge of a block key: a key equal to the provider's is
restated exactly when the render without it is the same.

## Alternatives considered

- Merge the provider's keys under `config.permissions` in the context. The
  direct reads would have followed, but nothing would stop a module from
  reading the raw block config again, which is how the gap began.
- An `upgrade` report of the key changes. `upgrade` writes files, and the
  change matters before anything is written. Doctor already compares the
  files with the render (BS304), so BS251 reuses that and runs in CI.
- Keep the old behavior and teach BS427 the exceptions. The provider would
  stay a second source that some checks ignore.

## Consequences

An install where the provider names a key for one of those actions and the
config does not checks the provider's key after `gen` or `upgrade`, which can
widen or narrow who passes. That is a minor release with a migration note. A
config that names the key renders byte-identical SQL. A test fails when a
module reads a block's `permissions` itself, and the type omits the field.
