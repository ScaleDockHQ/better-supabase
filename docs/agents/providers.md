# Provider adapters

A provider adapter implements a core port for one external service, such as
`PaymentProviderV2` for Mollie. It lives in `packages/<provider>` as
`@better-supabase/<provider>` (ADR 1394). `packages/mollie` is the template;
copy it, do not start from an empty folder.

## Adding a provider adapter

1. Find the port in `packages/better-supabase/src` (payments:
   `src/commerce/payments.ts`) and read how the existing implementation plugs
   in (`stripePayments`). The port, its types and errors, and any fake stay in
   core. Core never imports the adapter or a provider SDK.
2. Copy `packages/mollie` and rename it: `package.json` (private, peer
   dependency on `better-supabase`, `workspace:*` in `devDependencies`),
   `tsconfig.json`, `tsdown.config.ts`, `vitest.config.ts`, `oxlint.config.ts`,
   `turbo.json` (`"tags": ["published"]`), `LICENSE`, `README.md`.
3. Import only public subpaths of `better-supabase`. Use `fetch` with an
   injectable `fetch` unless the official SDK is clearly better and passes
   `minimumReleaseAge`.
4. Return `Result`s with `DbError`s, map provider failures into the shared
   vocabularies, and validate ids before they go into a URL path.
5. Tests live in the package's `tests/` folder against hand-written fixtures
   (`tests/fixtures/`). No test uses the network or a real key.
6. Repo wiring: a `knip.mts` workspace entry, a no-output prefix in
   `scripts/ci-changes.ts`, a docs page under
   `apps/docs/content/docs/(blocks)/blocks/` (state the provider API version
   and docs URL) with a `TOPIC_PAGES` entry in `scripts/docs-drift.ts`, the layout lists in `CONTRIBUTING.md` and
   `README.md`, and a changeset that names
   `better-supabase` and mentions the adapter in its text. Changesets does not
   version private packages, so one that names the adapter breaks the release
   (`pnpm check:changesets` fails on it).
7. Check with `pnpm check`, `pnpm knip`, `turbo boundaries`, `pnpm docs:drift`,
   `pnpm check:prose`, then `pnpm build` and `pnpm check:publish` in the
   package. Keep `"private": true` until publishing is enabled for the scope.

## Known lint calls

The adapter lint config turns off five `anti-slop` rules with finding counts,
because provider JSON is read off `unknown`. Keep the counts current if you
change the code; a new adapter measures its own.
