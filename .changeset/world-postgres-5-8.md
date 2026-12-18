---
"better-supabase": minor
---

Move the Supabase World to `@workflow/world` 5.5.1 and `@workflow/world-postgres` 5.8.0, and eve to 1.18.

| Peer                       | Before         | After          |
| -------------------------- | -------------- | -------------- |
| `workflow`                 | `>=5.8.0 <6`   | `>=5.13.0 <6`  |
| `@workflow/world`          | `>=5.4.0 <5.5` | `>=5.5.1 <5.6` |
| `@workflow/world-postgres` | `>=5.5.0 <5.6` | `>=5.8.0 <5.9` |
| `eve`                      | `>=1.6.0 <2`   | `>=1.18.0 <2`  |
| `@vercel/functions`        | `>=3.12.0 <5`  | `>=4.0.3 <5`   |
| `@vercel/connect`          | `>=2.9.6 <4`   | `>=3.0.3 <4`   |
| `@vercel/firewall`         | `>=1.2.6 <3`   | `>=2.0.2 <3`   |

- The `workflow-sdk` SQL module goes to version 11. Its World tables follow
  world-postgres 5.8.0: `workflow_events.consumed_through`,
  `workflow_runs.app_prefix`, two retention indexes, and the
  `workflow_lock_keys`, `workflow_lock_calls` and `workflow_swept_runs` tables,
  closed to the API roles. Run `better-supabase upgrade`, then generate the
  migration.
- The World still creates spec 8 runs, and it declares `consumedThrough` and
  `locks` off with `rateLimits`. `experimental_lock()` and
  `experimental_rateLimit()` stay unavailable on it.
- `queueScheduleProvider` implements eve 1.18's `getPayload` and
  `validateExpression`, so eve checks an expression before it asks a person to
  approve a schedule.
