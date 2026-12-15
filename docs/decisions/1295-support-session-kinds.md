# 1295: Keep support as the act kind and add a session kind

- Status: accepted
- Date: 2026-12-07
- Summary: Support sessions keep `act.kind` as `support` and add `session_kind`, `tenant_id`, authorizers and a per-kind write deny list

## Context

A reseller needs a support session that is limited to one tenant and cannot
write billing or membership changes. Existing checks read `act.kind = 'support'`.
Changing that value would drop those guarantees for every new kind.

## Decision

Impersonation is version 4. `act.kind` stays `support`. A session also carries
`act.session_kind` (default `support`) and, when the kind is scoped,
`act.tenant_id`. Authorizers are SQL functions tried in order after
`platform_support_authorizer`. A kind may force read-only, cap the TTL, and
deny writes by function, block or table through `support_kind_allows`. Audit
version 17 stores `support_kind` and can map a session kind to its own actor
kind. The upgrade floor stays at impersonation 3 and audit 16.

## Alternatives considered

Putting the kind in `act.kind` was rejected because `actor_may_write`, audit,
created-by and delegation all treat `support` as one kind.

## Consequences

An authorization provider that should narrow a scoped session has to read
`act.tenant_id` in its own templates. The library narrows `member_organization_ids`,
`tenant_ids_with` and `can()` when that claim is set. A four-argument
`before_support_start` hook still runs.
