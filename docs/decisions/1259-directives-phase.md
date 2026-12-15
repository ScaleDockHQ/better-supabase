# 1259: Directives for scope helpers

- Status: deferred (not built); revisit on the triggers under Consequences
- Date: 2026-11-26
- Summary: Directives for scope helpers: deferred, not built, with the triggers to revisit

## Context

The plan ends with `"use auth"`, `"use tenant"` and `"use permissions"` as sugar over the
scope helpers and the action shell. The functions stay the documented form.

## Decision

Compile each directive to the matching call (`withContext`, the tenant scope and the
permission gate) in a build transform wired by `withBetterSupabase`, with a Vitest
transform that applies the same rewrite in tests.

A Next.js SWC plugin is a Rust and WASM artifact pinned to each Next.js release (Next
16.5.0 today, ADR 1273). It cannot be built or verified in this repository's Node-only toolchain,
and a directive cannot carry a typed permission ref, so `"use permissions"` would need
a string key the type checker never sees.

## Consequences

Nothing ships in this change. Before building: decide the pinning policy per Next.js
release, whether `"use permissions"` takes a string key, and whether the transform
should run through the oxc parser the CLI already pins instead of SWC. Until then the
documented form is the helper functions.

Revisit this ADR when Next.js offers a stable transform hook that runs
JavaScript (not a Rust and WASM SWC plugin), or when the oxc-based transform is
chosen, and once the typed-key question for `"use permissions"` is decided.
