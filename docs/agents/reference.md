# Repository reference

`AGENTS.md` stays short so default context stays small. This page holds the
workspace layout, change checklists, decision workflow, pre-release pins and
rule index.

## Layout

```
packages/better-supabase/     the library and its CLI, skills/, schemas/, api/exports.json
packages/next-config/         createNextConfig() and security headers
packages/typescript-config/   tsconfig presets
packages/registry/            shadcn registry items and stubs
packages/mollie/              Mollie provider adapter
packages/moneybird/           Moneybird provider adapter
packages/exact-online/        Exact Online provider adapter
packages/visma-eaccounting/   Visma eAccounting provider adapter
packages/pipedrive/           Pipedrive provider adapter
apps/docs/, apps/marketing/   bettersupabase.com/docs and bettersupabase.com
apps/examples/*               one app per adapter (examples/monorepo/*: one package each)
tests/*                       bundle size, type matrix and benchmark, validation projects
supabase/                     local stack: schemas/, migrations/, tests/ (pgTAP)
scripts/                      repo checks, generators, agent-tasks/ and release scripts
docs/agents/, docs/decisions/ agent notes by topic, and ADRs
.agents/rules/, .agents/skills/ rules (linked from .cursor and .claude) and maintainer skills
```

The root `oxlint.config.ts` and `oxfmt.config.ts` extend Ultracite and hold
every lint and format rule; each workspace config extends the root one.

## When you change X, also update Y

| Change                                 | Also update                                                                                                                                                                                   |
| -------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| A subpath                              | exports map, `tsdown.config.ts`, `pnpm regen exports bundle`, README table                                                                                                                    |
| A public export                        | `pnpm regen exports`, review the `api/exports.json` diff                                                                                                                                      |
| An env key                             | the app's `env.ts`, all three Vercel environments, `turbo.json`, `.env.example`                                                                                                               |
| A CLI command or flag                  | its docs page under `cli/`, the help snapshot, the changeset                                                                                                                                  |
| A dependency bump                      | the catalog pin, "Pre-release pins" below, the changeset or commit note, an ADR                                                                                                               |
| A `typescript` bump                    | `oxlint-tsgolint` in the same commit                                                                                                                                                          |
| A Next.js bump                         | run `next dev` once in each Next.js app                                                                                                                                                       |
| A file move                            | Knip entries, the `tests/` mirror path, the folder's `meta.json` for a docs page                                                                                                              |
| A rename                               | the docs Naming page (`docs:drift` checks `lib/supabase/*` names), the changeset's old-to-new table                                                                                           |
| A block's permission key               | block-owned metadata (or `OPERATIONS`, `MODULE_PERMISSION_SCOPES` and `DEFAULT_ROLES` in `src/sql/modules`), the manifest's `entities.<key>.permissions`, `pnpm regen`, the block's docs page |
| The access token hook's claims         | `supabase/tests/database/permission_claim_bitset.test.sql` (the bitset claim stays under 160 bytes), the permissions docs page                                                                |
| A list option that has a per-call form | the `ListExtra` type, `list.mdx` and the config's own doc comment                                                                                                                             |
| A perf-sensitive change                | the bundle (with the CLI startup entry), type and benchmark baselines, before and after numbers in the commit                                                                                 |
| A user-visible change                  | a changeset (`pnpm changeset`)                                                                                                                                                                |

Area-specific rows live in
[`.agents/rules/also-update-library.mdc`](../../.agents/rules/also-update-library.mdc),
[`.agents/rules/also-update-blocks.mdc`](../../.agents/rules/also-update-blocks.mdc)
and
[`.agents/rules/also-update-repo.mdc`](../../.agents/rules/also-update-repo.mdc).

## Decisions

One ADR per decision in `docs/decisions` (copy `0000-template.md`, then run
`pnpm adrs` to write the index). Baseline raises, dependency moves, list,
archive and import rollouts edit their living record (1290 to 1294), not a new
ADR. `scripts/check-adrs.ts` checks the index and `archive/`.

## Pre-release pins

| Package                           | Version        | Why                                                         |
| --------------------------------- | -------------- | ----------------------------------------------------------- |
| `@orpc/server`                    | 2.0.0-beta.55  | `better-supabase/orpc` targets oRPC 2, which has no stable  |
| `@orpc/contract`, `@orpc/openapi` | 2.0.0-beta.55  | move with `@orpc/server`                                    |
| `c12`                             | 4.0.0-rc.4     | loads a `.ts` config through Node type stripping (ADR 0003) |
| `@supabase/pg-delta`              | 1.0.0-alpha.66 | `db diff` plans with its library (ADR 1171)                 |
| `@supabase/pg-topo`               | 1.0.0-alpha.10 | pg-delta's peer (ADR 1171)                                  |
| `@supabase/pg-parser`             | 0.1.7          | reads SQL, 0.x (ADR 1171)                                   |
| `oxc-parser`                      | 0.163.0        | reads TypeScript, 0.x (ADR 1171)                            |

Move each to its stable release when it ships, and update this list.

## Rules and agent notes

| Rule (`.agents/rules`)                    | Applies to                                               |
| ----------------------------------------- | -------------------------------------------------------- |
| `architecture`, `writing`, `git-workflow` | always                                                   |
| `code-conventions`                        | TypeScript files                                         |
| `lazy-imports`                            | `packages/better-supabase/src/**`                        |
| `also-update-library`, `-blocks`, `-repo` | the library, blocks and SQL, the repo                    |
| `docs-content`                            | `apps/docs/content/**`                                   |
| `reui`                                    | `apps/**`                                                |
| `local-dev-portless-agent-browser`        | `apps/**`                                                |
| `maintainer-skills`                       | skills, `skills-lock.json`, plugin manifests, changesets |

Topic notes under `docs/agents/`:
[`adapters`](adapters.md), [`blocks`](blocks.md), [`cli`](cli.md),
[`commands`](commands.md), [`core`](core.md), [`database`](database.md),
[`eve`](eve.md), [`formatting`](formatting.md), [`nextjs`](nextjs.md),
[`providers`](providers.md), [`tooling`](tooling.md) and
[`vercel-upstream-issues`](vercel-upstream-issues.md).
