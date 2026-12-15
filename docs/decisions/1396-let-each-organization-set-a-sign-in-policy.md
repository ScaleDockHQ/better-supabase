# 1396: Let each organization set a sign-in policy

- Status: accepted
- Date: 2026-12-15

## Context

`mfa_satisfied()` passes a user without a verified factor, so it protects people
who chose MFA and can't require it. SSO is enforced per email domain
(`enforce_sso` on a verified domain), so a member with an address at another
domain signs in with a password. An organization that has to require MFA or SSO
of all its members had no setting for it.

## Decision

`blocks.mfa.options.signInPolicies` adds the table `sign_in_policies`, one row
per tenant: `required_aal` (`aal1` or `aal2`), `phishing_resistant` and
`require_sso`. `sign_in_satisfied(tenant)` compares the session with the row,
and reads the `aal` and `amr` claims. `require_sso` needs a `sso/saml` entry
whose provider belongs to that tenant.

The check sits in two places. `can()` and `tenant_ids_with()` ask
`sign_in_satisfied`, so a `security definer` function, which row level security
doesn't reach, refuses as well. The policies that `options.policies` generates
also exclude the rows of `sign_in_blocked_ids()` on every table with the tenant
column. `mfa_satisfied(tenant)` is the form for one tenant.

`update_sign_in_policy` checks `sso.manage`, is human-only (ADR 1395), and
refuses a policy the caller's own session doesn't meet. An API key, a service
principal, a support or impersonation session and the service role pass,
because none of them has a sign-in to check.

The option is off by default. Without it the generated SQL doesn't change.

## Alternatives considered

- **Columns on the organizations table.** Many apps map their own table there,
  and would have to add three columns.
- **Only restrictive policies.** They don't apply inside `security definer`
  functions, which most blocks use for their reads and writes.
- **The access token hook.** A token belongs to a user who can be in several
  organizations. Refusing the token would lock the member out of all of them.
- **Hide the organization from `member_organization_ids()`.** The app could then
  no longer show the member which step is missing.

## Consequences

An organization can require MFA, passkeys or SSO without a deployment. The app
has to handle an organization whose policy the session doesn't meet: `get`
returns `satisfied: false`. A policy that compares the tenant with
`member_organization_ids()` alone is not covered unless `policies` is on or the
policy adds `sign_in_blocked_ids()`.
