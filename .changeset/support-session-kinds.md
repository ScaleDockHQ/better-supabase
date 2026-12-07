---
"better-supabase": minor
---

Impersonation 4 adds session kinds. `act.kind` stays `support`. A session also carries `act.session_kind` and, when the kind is scoped, `act.tenant_id`. Configure `authorize`, `kinds` and `excludeTargets` to opt in. The platform authorizer is still the default, and a four-argument `before_support_start` hook still runs.

Audit 17 stores `support_kind` and can map a session kind with `actorKinds`.

Run `better-supabase upgrade`, generate a migration, then `add --adopt`. Nothing changes until `authorize` or `kinds` is set. A provider that should narrow a scoped session reads `act.tenant_id` in its templates.
