# better-supabase agent guide

Maintainer guide for this repository. Consumer skills ship in
`packages/better-supabase/skills`. `CLAUDE.md` imports this file (`@AGENTS.md`).

`better-supabase` is an ESM library with subpath exports, plugins, blocks
(`better-supabase/blocks/*`), and an inlined CLI (`src/cli`). Full workspace
layout, change checklists, pre-release pins and rule tables live in
[`docs/agents/reference.md`](docs/agents/reference.md).

## Commands

- `pnpm install` (pnpm 12, Node 26).
- `pnpm agent:check --plan [paths...]`: read-only plan of owning workspaces,
  guides, generated outputs, fast local checks, prerequisites and deferred CI.
- `pnpm check` (or `pnpm agent:check [paths...]`): fast local check of changed
  files (format, lint, typecheck, mirrored tests and cheap freshness checks).
  Hooks run `pnpm check`.
- `pnpm verify`: full gate across every workspace. Pull request CI runs
  `.github/workflows/verify.yml` with `affected: true` (static lanes, affected
  workspace typechecks/tests, and 18 `better-supabase` coverage shards when the
  library is affected; ADR 1230), plus integration shards when stack inputs
  change. Pushes to `main` run the full `pnpm verify` across every workspace.
  Run `pnpm verify` locally only to reproduce a CI failure.
- `pnpm fix` (`ultracite fix`), `pnpm regen` (rewrites stale generated files),
  `pnpm block:prove <block>` (unit, golden, pgTAP and integration for a block),
  `pnpm suppressions:check`, `pnpm check:agent-docs`, `pnpm check:prose`,
  `pnpm check:no-permdock`.
- Stack commands: `pnpm supabase:start`, `pnpm supabase:reset:library`,
  `pnpm supabase:test`, `pnpm test:integration`.

Every root script is documented in
[`docs/agents/commands.md`](docs/agents/commands.md).

## Core invariants

Full text in [`.agents/rules/architecture.mdc`](.agents/rules/architecture.mdc).

1. Core runtime depends only on `@standard-schema/spec` and Supabase packages;
   CLI and Node entries add four exact-pinned parsers/planners (ADR 1171).
2. Generated code calls inferring functions (`defineSchema`), never `declare module`.
3. Repository methods return `Result` with plain `DbError`; only `.orThrow()` throws.
4. Runtime entries import no Node built-ins (`NODE_ENTRIES` lists exceptions).
5. Rows keep configured casing (`snake` or `camel`); `$client` and `queryRaw`
   keep database names.
6. Auth reads cookies via `@supabase/ssr` and only the proxy refreshes tokens.
7. Plugins and extension interfaces carry `apiVersion: 1`.
8. Imports stay at module top; lazy loads live in `.agents/rules/lazy-imports.mdc`.
9. better-supabase never depends on an authorization library; only the Create
   page names PermDock as one optional choice.

## Conventions and hard rules

- TypeScript 7.1 native `tsc` everywhere except `tests/types/ts-6` (6.0.3) and
  `tests/types/ts-7` (7.0.2). Erasable syntax only; `isolatedDeclarations` in
  packages (explicit return types on exports).
- Exhaustive `switch` ends with `never`. Type assertions require `// SAFETY:`;
  no `as unknown as T` outside tests. Do not add unexplained suppressions
  (`pnpm suppressions:check`).
- Tests live in each workspace's `tests/` mirroring `src/`. Fix the code, not
  the test.
- Never edit generated files by hand (`database.types.ts`, `*.generated.*`,
  `api/exports.json`); use `pnpm regen`.
- Never edit a pushed migration; edit `supabase/schemas` and generate a new one.
- Never commit secrets or bypass `minimumReleaseAge`.
- Prose follows [`.agents/rules/writing.mdc`](.agents/rules/writing.mdc)
  (`pnpm check:prose`). Git and PR workflow follow
  [`.agents/rules/git-workflow.mdc`](.agents/rules/git-workflow.mdc).

## Topic notes

Read the note for the area you touch before editing:
[`adapters`](docs/agents/adapters.md), [`blocks`](docs/agents/blocks.md),
[`cli`](docs/agents/cli.md), [`commands`](docs/agents/commands.md),
[`core`](docs/agents/core.md), [`database`](docs/agents/database.md),
[`eve`](docs/agents/eve.md), [`formatting`](docs/agents/formatting.md),
[`nextjs`](docs/agents/nextjs.md), [`providers`](docs/agents/providers.md),
[`reference`](docs/agents/reference.md), [`tooling`](docs/agents/tooling.md),
[`vercel-upstream-issues`](docs/agents/vercel-upstream-issues.md).

<!-- BEGIN:turborepo-agent-rules -->

# This is NOT the Turborepo you know

Turborepo configuration, task behavior, and CLI commands can vary between installed versions and may differ from your training data. Resolve the `turbo` package from this file's directory or relevant workspace; in monorepos, it may not be visible from the repository root. For example, run `node -p "require.resolve('turbo/package.json')"` from a workspace that depends on `turbo`.

Read `docs/README.md` inside that installed package first, then read the relevant pages from its `docs/` directory before changing Turborepo configuration or commands. Heed deprecation notices. These bundled docs match the installed package version and are available without network access.

This block is written and re-added by `turbo` before repository-scoped commands when an AI agent is detected. In the Turborepo source repository, its template is defined in `crates/turborepo-cli/src/cli/agent_guidance.rs`. Removing the managed block while updates are enabled means a later qualifying invocation will add it again. Set `"agentGuidance": true` in the root `turbo.json` or `turbo.jsonc` to opt in; this does not remove an existing block. Keep the block committed with your work to avoid an uncommitted change on the next agent invocation.
<!-- END:turborepo-agent-rules -->

<!-- BEGIN:reui-agent-rules -->

## ReUI design rules (every UI edit, follow-ups included)

This project uses an existing design system: ReUI on shadcn/ui. Keep its look. Generic frontend advice (vary fonts or themes, gradients, page-load or staggered reveals, "2-3 intentional motions", Framer Motion) does not apply here, and other design skills lose where they disagree.

1. Use installed components first (`components/ui`, `components/reui`): tables `data-grid`, filtering `filters`, boards `kanban`, modals `Dialog` or `AlertDialog`, toasts `sonner`. Never set height, radius, padding, shadow or motion on them; use `size`, `variant`, `spacing`.
2. Color: semantic tokens. State: `<Badge variant="success-light">` from `@/components/reui/badge` at default size, or Alert variants. Raw palette only for categorical identity, with its `dark:` pair.
3. Spacing: `gap-*` on the parent: `gap-1` to `gap-2` in a row, `gap-3` to `gap-4` between groups, `gap-6` to `gap-8` between sections. Type: `text-sm` body, `text-xs` meta, nothing smaller; never resize FrameTitle or CardTitle.
4. Motion: installed parts already animate; never retime them. Yours: hover `transition-colors`; reveal `duration-200 ease-[cubic-bezier(0.22,1,0.36,1)]`; transform and opacity only; never `transition-all`, bounce, or a stagger on table rows or lists of 20+; at most 1 entrance per view; `MotionConfig reducedMotion="user"` plus `motion-reduce:`.
5. Every data region: empty state with an action, `Skeleton` loading, inline error with Retry.
6. Before UI code, write the plan from `.agents/skills/reui/SKILL.md` in your reply. Before you finish, run its self-check on the files you changed and fix every hit (2 rounds at most). Full rules: `.agents/skills/reui/SKILL.md`. If that folder is missing, call the `reui` MCP tool `get_agent_skill`.

Managed by the ReUI installer. Edits between the markers are replaced on the next run.
<!-- END:reui-agent-rules -->
