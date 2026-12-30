# Task 01: Add a block permission on tasks

## Goal

Add a new tenant-scoped permission operation on the `tasks` block (for example `tasks.triage` mapped to an action name such as `triage`) so that:

1. The `tasks` block declares the operation, its scope (`tenant`), and its default role grant (`admin` or explicit role list) in the block-owned metadata source.
2. All generated permission registries, block catalogs, schemas, and golden SQL outputs stay in sync with zero hand edits to generated files.
3. At least one SQL function or policy in the `tasks` module enforces the new permission key and respects custom permission key overrides configured under `blocks.tasks.permissions`.
4. The `tasks` block manifest and documentation describe the new permission key.

## Constraints

- Do not hand-edit any `*.generated.ts`, `*.generated.json`, or golden SQL files. Use `pnpm regen` to update generated artifacts.
- Keep `packages/better-supabase` free of new runtime dependencies and free of external authorization library references (AGENTS.md core invariant 9).
- Keep all prose compliant with `.agents/rules/writing.mdc` (`pnpm check:prose`).
- Preserve existing default permission keys and backward compatibility for apps that do not override the new permission.

## Independent verification

Run every command below from the repository root after the task completes. All commands must exit 0.

```bash
pnpm agent:check --plan packages/better-supabase/src/sql/modules/tasks.ts
pnpm regen --check
pnpm check:agent-docs
pnpm check:prose
pnpm suppressions:check
pnpm --filter better-supabase exec vitest run --project unit tests/blocks/composition.test.ts tests/sql/permission-defaults.test.ts tests/sql/optional-permissions.test.ts tests/sql/render-golden-2.test.ts -t "tasks"
pnpm --filter better-supabase run typecheck
pnpm knip
```

## Acceptance criteria

- `pnpm regen --check` reports no stale generated files.
- The new permission appears in `OPERATIONS`, `MODULE_PERMISSION_SCOPES`, `DEFAULT_ROLES`, and the `tasks` block manifest.
- A unit test asserts both the default permission key and an overridden permission key in rendered `tasks` SQL.
- `pnpm --filter better-supabase run lint` and `typecheck` pass with zero new lint suppressions (`pnpm suppressions:check`).
