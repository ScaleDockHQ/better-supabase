# Task 02: Add a doctor finding with a SQL fixture pair

## Goal

Add a new SQL doctor rule (or extend an existing rule's detection) in `packages/better-supabase/src/cli/doctor/` with a committed regression fixture pair:

1. One positive SQL fixture that must trigger the finding with the expected rule code and severity.
2. One negative SQL fixture that represents the safe pattern and must produce zero findings for that rule code.
3. Registration of the rule code, severity, documentation metadata, and unit test coverage, including metamorphic stability checks.

## Constraints

- The rule must parse SQL structurally (using `@supabase/pg-parser` AST or existing schema-reader helpers) rather than brittle line-only regexes where SQL formatting can vary.
- No new runtime dependencies; CLI rules remain inside `packages/better-supabase/src/cli/doctor/`.
- Exported functions must carry explicit return types (`isolatedDeclarations`).
- Keep prose in messages and docs compliant with `.agents/rules/writing.mdc` (`pnpm check:prose`).
- Do not introduce unexplained lint or type suppressions (`pnpm suppressions:check`).

## Independent verification

Run every command below from the repository root after the task completes. All commands must exit 0.

```bash
pnpm agent:check --plan packages/better-supabase/src/cli/doctor/
pnpm check:prose
pnpm suppressions:check
pnpm --filter better-supabase exec vitest run --project unit tests/cli/doctor/rules.test.ts tests/cli/doctor/metamorphic.test.ts tests/cli/doctor/metadata.test.ts
pnpm --filter better-supabase run typecheck
pnpm --filter better-supabase run lint
pnpm knip
```

## Acceptance criteria

- Running the doctor over the positive fixture emits the expected finding code at least once with an actionable remediation message.
- Running the doctor over the negative fixture emits zero findings for that rule code.
- Reformatting, reordering statements, or wrapping statements in a `do` block preserves the finding result (metamorphic test passes).
- Rule metadata and CLI doctor tests pass without lowering coverage thresholds.
