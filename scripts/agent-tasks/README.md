# Repeatable agent tasks

These task specifications define bounded, repeatable evaluation tasks for coding agents working in this repository. Each task states the goal, constraints, and independent verification commands without embedding an implementation solution.

- [`01-block-permission-tasks.md`](01-block-permission-tasks.md): Add or change a permission on the `tasks` block and propagate it through generated registries, manifests, SQL, and tests.
- [`02-doctor-finding-fixture-pair.md`](02-doctor-finding-fixture-pair.md): Add a doctor finding with a positive and negative SQL fixture pair and verify determinism and metamorphic stability.

## Running a task

1. Start from a clean worktree on `origin/main`.
2. Give the agent only the task file and repository instructions.
3. Run the verification commands listed in the task file independently after the agent finishes.
4. Record first-run pass rate, wall time, and any failures in `pnpm agent:check` or `pnpm verify`.
