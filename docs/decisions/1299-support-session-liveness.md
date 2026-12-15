# 1299: A support token is live only while its session row is

- Status: accepted
- Date: 2026-12-07
- Summary: A support token is live only while its session row is open and unexpired

## Context

Assigning, detaching or disabling a partner ends the `support_sessions` row.
The access token already minted for that session stays valid until `exp`, and
policies that only read `act.tenant_id` keep allowing it. A provider and
better-supabase also have to agree on which tenant and kind are in force, or
one of them filters and the other does not.

## Decision

`better_supabase.support_session_live()` is true when the token has no `act`,
and when `act.kind` is not `support`. A support token is live only when the
`support_sessions` row for `act.session_id` exists, has `ended_at` null and
`expires_at` after `now()`. `support_tenant_id()` and `support_session_kind()`
return null unless the token is a live support session. `supportTenantMatch`,
the support branch of `actor_may_write` and `support_kind_allows` call the
liveness function, so a revoked grant fails on the next statement.

When `act.tenant_id` is set, or the support session is no longer live,
`is_platform`, `platform_can` and the platform arm of `can()` are false. The
target's platform roles do not apply inside a scoped session, and ending the
session does not hand those roles back to a token that has not expired.

The session claim includes `act.grant_ref`. An authorization provider narrows
with `support_tenant_id()`, `support_session_kind()` and
`support_kind_allows_permission(permission)`, or with the `{sessionKind}`
placeholder, which expands to `support_session_kind()`.

## Alternatives considered

Checking the row from the application on every request leaves SQL policies
trusting the token until `exp`. Putting the tenant id only in the claim, with
no row check, has the same hole. Treating every `act` as a support session
would revoke agent tokens, which do not have a `support_sessions` row.

## Consequences

A layout that does not install impersonation keeps `support_session_live()`
true, so today's write check is unchanged. Policies call the helpers as
`(select ...)`, once per statement. A provider that still reads
`act.tenant_id` directly will allow a token whose row has ended.
