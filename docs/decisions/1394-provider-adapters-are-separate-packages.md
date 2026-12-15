# 1394: Provider adapters are separate packages that depend on better-supabase as a peer

- Status: accepted
- Date: 2026-12-13
- Summary: Provider adapters are separate private packages `@better-supabase/<provider>` that depend on better-supabase as a peer

## Context

The library ships one provider implementation in its core, `stripePayments`,
and keeps the payment port (`PaymentProvider`, `PaymentProviderV2`) next to it.
Dutch and other European businesses need Mollie, and later e-invoicing
networks, accounting packages and carriers, each with its own API, versions and
release cadence. Putting every provider in core would grow the library bundle,
tie provider fixes to library releases, and pull provider SDKs into
`dependencies` (invariant 1 keeps core to `@standard-schema/spec` and the
Supabase packages).

## Decision

- Core keeps the port: the interface, its types and errors, the block logic and
  an in-memory or fake implementation for tests. Core never imports an adapter
  package, never depends on a provider SDK and never calls a provider API.
- Each provider adapter is a workspace package in `packages/<provider>` named
  `@better-supabase/<provider>`. The first one is `packages/mollie`
  (`@better-supabase/mollie`), which every later adapter copies.
- An adapter depends on `better-supabase` as a peer dependency
  (`peerDependencies`, with `workspace:*` in `devDependencies`) and imports only
  public subpaths, such as `better-supabase` and `better-supabase/commerce`.
  A provider SDK is a regular dependency of the adapter only when it is clearly
  better than `fetch` and passes `minimumReleaseAge`. Mollie uses plain `fetch`
  with an injectable `fetch`.
- Adapter packages stay `"private": true` until the maintainer enables
  publishing for the `@better-supabase` npm scope. Changesets already skip
  private packages (`privatePackages.version: false`); removing `private` and
  adding the scope to the trusted publishing setup is the whole switch.
- The Turborepo tag is `published`, so `turbo boundaries` keeps adapters from
  importing apps, examples or tests from day one.
- Stripe stays in core, as ADR 0010 records. Moving it out is a breaking change
  for a later decision.

## Checklist for a new adapter package

1. Copy `packages/mollie` to `packages/<provider>` and rename the package.
   Keep `package.json` (exports with the `@better-supabase/source` condition,
   scripts `build`, `check:publish`, `lint`, `test` and `typecheck`, peer on
   `better-supabase`), `tsconfig.json` (extends `library.json`),
   `tsdown.config.ts`, `vitest.config.ts`, `oxlint.config.ts`, `turbo.json`
   (`"tags": ["published"]`) and `LICENSE`.
2. Put the code in `src/` and the tests in `tests/`, mirroring the source path.
   Test against hand-written fixtures with an injected `fetch`; no test calls a
   network.
3. Implement the core port exactly (`apiVersion`, `Result`s with `DbError`s,
   the shared failure and reversal vocabularies). Say in the docs page which
   provider API version and docs URL you followed.
4. Add `"packages/<provider>": {}` to `knip.mts` and a prefix rule with no
   outputs to `scripts/ci-changes.ts`.
5. Add the docs page under `apps/docs/content/docs/(blocks)/blocks/` and list
   it in the folder's `meta.json` and in `TOPIC_PAGES` of
   `scripts/docs-drift.ts`. Add a line to the layout lists in
   `CONTRIBUTING.md` and `README.md`.
6. Add a changeset that names `better-supabase` and mentions the new package in
   its text (`pnpm check:changesets` refuses one that names a private package),
   and run `pnpm install` so the lockfile
   knows the workspace.
7. Run `pnpm check`, `pnpm knip`, `turbo boundaries`, `pnpm docs:drift` and
   `pnpm check:prose`, and in the package `pnpm build` and `pnpm check:publish`.
8. Do not remove `private` until publishing is enabled for the scope.

## Alternatives considered

- Provider code in core behind subpaths, as Stripe is today. Rejected: it ties
  provider fixes to library releases and grows the package for every consumer.
- One `@better-supabase/providers` package. Rejected: each provider then ships
  every other provider's code and risks, and a breaking change in one forces a
  major for all.
- Providers outside this repository. Rejected for now: the shared test and
  boundary tooling and the lockstep with the port matter more while the port
  is at version 2.

## Consequences

Core stays small and provider-free. A new provider is a self-contained package
with a known shape. The cost is one more workspace per provider in install and
CI time, and a peer range to keep honest when the port changes. If the port
changes incompatibly, it ships a new `apiVersion` and adapters follow.
