# 1277: Take turbo 2.11.14 before its release age

- Status: accepted
- Date: 2026-12-06

## Context

`minimumReleaseAge` is 1440 minutes, and the repo standard says not to bypass
it. turbo 2.11.14 was published on 2026-12-06 at 08:17 UTC, and the owner asked
for every ScaleDock repository to move to it on the same day, so CentraKit,
PermDock and better-supabase run the same turbo.

## Decision

The catalog pins `turbo` and `eslint-plugin-turbo` at 2.11.14, and
`pnpm-workspace.yaml` lists `turbo`, `eslint-plugin-turbo` and the six
`@turbo/*` platform binaries at exactly 2.11.14 under
`minimumReleaseAgeExclude`. The entries are dropped after 2026-12-07 08:17 UTC,
when the release passes the gate on its own.

## Alternatives considered

Waiting one day for the release age. The owner chose to move now.

## Consequences

For one day the repository installs a turbo release younger than the gate. The
exclude names exact versions only, so no other package skips the gate.
