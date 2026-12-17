# Contributing

Thanks for contributing to better-supabase. This repository is a pnpm and Turborepo monorepo with one published package, `better-supabase` in `packages/better-supabase`, which also ships the `better-supabase` CLI from `src/cli`. Maintainer rules and invariants live in [`AGENTS.md`](./AGENTS.md).

## Requirements

- Node.js 26 LTS (`devEngines` downloads it)
- pnpm 12.23.0, the version pinned in `packageManager`
- The [Supabase CLI](https://supabase.com/docs/guides/local-development/cli/getting-started), installed by `pnpm install`, for the integration suites. Its stack engine runs natively, without Docker.
- The Vercel CLI, to pull the hosted environment variables (maintainers only; everything runs without them)

`devEngines` in `package.json` downloads the right Node version for pnpm. npm and Yarn are not supported. Any pnpm 11 or later switches to the pinned version on its own. Install pnpm with its [standalone installer](https://pnpm.io/installation) rather than Corepack, because pnpm does not switch versions when Corepack runs it.

## Setup

```bash
pnpm install
pnpm run verify
```

`pnpm install` runs `lefthook install` through the `prepare` script, so the Git hooks are set up locally.

### First local run

```bash
pnpm install
vercel link                # maintainers: link the scaledock team's project
pnpm env:pull              # maintainers: hosted keys in .env.local
pnpm supabase:start        # creates the signing key if missing, then the native stack; its URLs and Portless URLs in .env.development.local
pnpm dev:portless          # docs, marketing and the examples over HTTPS
```

The first `pnpm dev:portless` asks to trust the Portless certificate authority. The apps are then served on stable HTTPS URLs:

| App             | URL                            |
| --------------- | ------------------------------ |
| Marketing       | `https://www.localhost`        |
| Docs            | `https://docs.localhost/docs`  |
| Next.js example | `https://example.localhost`    |
| eve example     | `https://eve.localhost`        |
| Vite example    | `https://vite-react.localhost` |

The seed creates two users in the Acme organization, both with the password `password123`: `admin@acme.test` (role `admin`) and `member@acme.test` (role `member`).

### Commands

| Command                  | What it does                                                              |
| ------------------------ | ------------------------------------------------------------------------- |
| `pnpm run verify`        | Format check, lint, prose, typecheck, boundaries, tests, doctor and audit |
| `pnpm dev:portless`      | Docs, marketing and the examples on `.localhost` URLs                     |
| `pnpm run build`         | `turbo run build`                                                         |
| `pnpm run test`          | Unit and type tests                                                       |
| `pnpm typecheck:matrix`  | Published types against TypeScript 6 and 7                                |
| `pnpm typecheck:perf`    | Type-instantiation and `gen` time benchmark on 150- and 250-table schemas |
| `pnpm size`              | Bundle size baselines and the WinterTC import check                       |
| `pnpm test:integration`  | Integration tests against a running `supabase start` stack                |
| `pnpm supabase:reset`    | Rebuilds the local database from the migrations and the seed              |
| `pnpm supabase:test`     | pgTAP tests, after either reset                                           |
| `pnpm db:gen`            | Regenerates the typed client in every example and validation project      |
| `pnpm run check:publish` | publint on the package manifest                                           |
| `pnpm run format`        | Format with Oxfmt                                                         |
| `pnpm run fix`           | Format and apply lint fixes with Ultracite                                |
| `pnpm changeset`         | Add a changeset for a user-visible change                                 |

The local stack runs on the Supabase CLI's stack engine without Docker. The CLI picks its ports for each checkout and branch, so worktrees run their own stacks side by side; `pnpm supabase:start` writes the URLs and keys to `.env.development.local`, which `pnpm test:integration` and `pnpm db:gen` load. Run it again after switching branches. After you edit `supabase/schemas`, create the migration with `pnpm supabase:diff <name>` (see `docs/agents/database.md`).

`pnpm supabase:start` and `pnpm supabase:reset` create the stack's ES256 signing key in `supabase/signing_keys.json` (gitignored) when it is missing; `supabase/config.jsonc` loads it, and the integration tests sign their tokens with it.

## Layout

```text
packages/better-supabase   the published library, the better-supabase CLI and its consumer skills
packages/next-config       shared Next.js config for docs and marketing
packages/mollie            @better-supabase/mollie, a private provider adapter (ADR 1394)
packages/moneybird         @better-supabase/moneybird, a private sync adapter for Moneybird
packages/exact-online      @better-supabase/exact-online, a private sync adapter for Exact Online
packages/visma-eaccounting @better-supabase/visma-eaccounting, a private sync adapter for Visma eAccounting
packages/pipedrive         @better-supabase/pipedrive, a private import source for Pipedrive
packages/typescript-config tsconfig presets
apps/docs                  bettersupabase.com/docs (Fumadocs)
apps/marketing             bettersupabase.com
apps/examples/*            one runnable app per adapter
tests/*                    bundle size, the TypeScript matrix and validation ports
supabase/                  the local stack: schemas, migrations, seed and pgTAP tests
docs/                      agent notes and architecture decision records
```

## Architecture

The package is one ESM module with subpath exports. The runtime entries import no Node built-ins, so they run on every WinterTC runtime; the CLI, `postgres` and `testing` entries run on Node. The CLI introspects the local database and writes `database.types.ts` and `generated.ts` into each app, and those files carry every type through inferring functions, without `declare module`. The examples and the integration suite run against the fixture schema in `supabase/`. [`AGENTS.md`](./AGENTS.md) lists the invariants.

## Deploy and release

Docs and marketing deploy to Vercel as two services of one project (`vercel.json`), on the domain bettersupabase.com: `/docs` goes to the docs app and everything else to marketing, in the `fra1` region. Only `main` deploys (`git.deploymentEnabled`). The project-wide `ignoreCommand` runs `scripts/vercel-ignore-build.sh`, which builds only when `apps/docs`, `apps/marketing`, the Vercel config or a package version changed since the last deployment, so ordinary library commits do not rebuild the sites. Docs pick up library changes at the next release.

The npm package is released by `.github/workflows/release.yml`: changesets open a version pull request, and merging it publishes to npm with provenance when the `NPM_PUBLISH` variable is set.

## Commits

Commit messages follow [Conventional Commits](https://www.conventionalcommits.org/). Lefthook runs commitlint on `commit-msg`.

Allowed types: `feat`, `fix`, `docs`, `chore`, `ci`, `refactor`, `test`, `perf`, `style`, `revert`. The subject is lower-case. The header has no length limit.

```
feat(sql): add the vector search module
docs: explain read replicas
```

## Pull requests

- Open a [feature request](https://github.com/ScaleDockHQ/better-supabase/issues/new?template=feature.yml) before adding a subpath, changing an exported identifier, or adding a CLI flag.
- Every user-visible change needs a changeset (`pnpm changeset`). The two packages are in one `fixed` group, so a changeset for either releases both.
- Follow the "When you change X, also update Y" table in [`AGENTS.md`](./AGENTS.md).
- Docs pages are Fumadocs MDX. Each has a `title` and `description` in its frontmatter, no `# h1`, and a place in its folder's `meta.json`.

## Code of conduct

This project follows the [Contributor Covenant](./CODE_OF_CONDUCT.md).

## Security

Do not open public issues for vulnerabilities. See [`SECURITY.md`](./SECURITY.md).
