# Adapters

Framework adapters (`hono`, `edge`, `node`, `astro`, `nuxt` and the rest),
the clients (`client`, `client/native`) and the local-first entries
(`powersync`, `sqlite`, `tanstack-db`), which are data engines.

## Shared guards

- Every server adapter takes the same guard options, `BlockRequireOptions`
  (`roles`, `roleClaim`, `requireTenant`, `authorize`), and every
  `bsb.action` takes `BlockActionOptions` (the same guards plus `input`).
  Add a guard there, not in one adapter, so `bsb.require`, `bsb.authed`,
  `bsb.routes`, `bsb.action` and the Next.js helpers stay in step.
- The fixture puts the role in the top-level `user_role` claim, so the
  examples pass `roleClaim: "user_role"`. The default is `app_metadata.role`;
  the top-level `role` claim is `authenticated` for every signed-in user.
- `bsb.routes` types `ctx.params` from the route key. Keep the compiled
  routes typed with `never` params (`src/edge/routes.ts`): a cast from the
  key-typed map to a record of handlers is not comparable.

## Removed upstream adapters

`@supabase/server` deprecated its Hono, H3, Elysia and NestJS adapters on
2026-10-05 and removes them on 2026-12-01 (Supabase Middleware 1.0 went stable
on 2026-09-30). None of better-supabase's adapters imports them, directly or
through a re-export: the server and every adapter run on `@supabase/middleware`
entries and the bridges in `src/bridges` (ADR 0008), and token verification
uses core `@supabase/server` (ADR 1314). `tests/server/removed-upstream-apis.test.ts`
fails on a new import of `@supabase/server/adapters/*` in the library, the apps
or the scripts. `@supabase/server/middleware/*` and `/core` are supported.
The row for this is in the Upstream issues page under `supabase/server`.

## Hooks

- A hook reads the latest props from an effect through `useEffectEvent`, and
  never lists that function as a dependency: it is new on each render. A
  function the app calls from an event handler (`run`, `upload`, `signIn`)
  reads them from a ref written in `useLayoutEffect` instead, because an
  Effect Event may be called only from effects (ADR 1275).
- `pnpm --filter better-supabase test:compiled` compiles every hook file with
  the React Compiler and fails on a function the compiler would skip. Keep
  conditionals (`?:`, `??`, `?.`) out of `try` and `catch` inside a hook, and
  write refs in effects, not during render.
- React destroys layout and passive effects when an `<Activity>` hides a
  route, and keeps the state. A cleanup that must run only on a real unmount
  (aborting an upload) goes in `useInsertionEffect`, whose cleanup React runs
  on unmount alone (ADR 1276). `mountHook` in `tests/fixtures/react-root.ts`
  renders a hook in real React with `hide()`, `show()` and Strict Mode; use
  it for anything the synchronous runtimes cannot model.
- A test runtime's `useEffectEvent` returns a new function on each render
  (`tests/fixtures/hook-runtime.ts`), so an Effect Event in a dependency array
  shows up as a render loop.

## Loading in Node

- `tests/bundle` imports each adapter in plain Node ESM (`NODE_LOADED`).
  A new adapter goes on that list. Import peers by a specifier Node ESM
  resolves. `./next` is the exception that needs care: its server code imports
  the `next/dist/client/components/*.js` files, because `next/navigation` does
  not build in Turbopack route handlers (see `nextjs.md`).
- `./expo` stays off the list: expo-server 58's ESM build has extensionless
  relative imports that only Metro resolves.
- Frameworks are typed structurally where possible, so an adapter adds no
  peer. An SDK the adapter calls at runtime is an optional peer loaded
  lazily (invariant 12).

## Native and local-first

- `client/native` and `react/native` import React Native or Expo modules and never load in Node; test them with the fakes in
  `tests/fixtures` and keep their logic in modules that don't import those
  packages.
- Expo packages follow the SDK's version line (57.x). The trust policy
  (`trustPolicy: no-downgrade`) rejects some fresh releases; pin a release
  older than 30 days instead of an exception. Query versions with
  `curl https://registry.npmjs.org/<pkg>` when `pnpm view` fails.
- Queries over a local executor (PowerSync, SQLite) get their own
  `scope` in `createQueries`, so local and PostgREST results never share a
  TanStack Query cache entry.
- The local-first engines run on `localEngine` (`src/bindings/data-engine.ts`):
  `connect` swaps the executor `bsb.db` runs on, `local` routes the other
  tables to PostgREST, and `changes` drives `liveEngine`. The data contract
  suite in `tests/bindings/data-hooks.test.ts` runs on every engine; a new
  engine joins its list.

## Offline packs

- `definePack` lives in `src/powersync/pack.ts`; `powersync streams` compiles
  packs in `src/cli/powersync/packs.ts` (pure, given a `PackSource`) and
  `pack-streams.ts` builds that source from the rendered files. The shared
  table readers are in `tables.ts`, so `streams.ts` stays under the line cap
  and no module imports in a cycle.
- CLI code imports SQL helpers through `../../sql/index.ts`, which the CLI
  build keeps external as `better-supabase/sql`. Importing a file under
  `src/sql` directly inlines the module context into the CLI chunk (it grew
  the `./cli` closure by 174 KB gzip once).
- A pack table's filter comes from its rendered select policies; a new policy
  shape needs a branch in `accessTerm` before a pack can sync the table.

## Fixture modules for a block

- Install a block's SQL module from `apps/examples/nextjs` with
  `pnpm exec better-supabase upgrade`, then
  `pnpm supabase:diff <name>`.
- Run `pnpm exec better-supabase add --adopt` after that migration exists. A
  data migration stamped before the schema migration fails on reset; delete
  it and run the command again.
- On a VM where lefthook's `prepare` fails, install with `CI=1 pnpm install`.
