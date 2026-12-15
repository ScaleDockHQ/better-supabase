# 1296: Ship partners as a block

- Status: accepted
- Date: 2026-12-07
- Summary: Partners are a block: tenant assignment, `partner_can`, and ending support sessions when a partner is disabled

## Context

Ending a support session when a partner is disabled, listing a partner's
tenants inside a policy, and deciding who may offer a contract all need a
definition the library can call. App code cannot give those three guarantees.

## Decision

The `partners` block stores partners, members and scopes, and adds `partner_id`
on the tenant table named by `tenantKey`. `assign_tenant_partner` and
`detach_tenant_partner` require a platform permission. `partner_can` is false
when the token carries `act`. `partner_tenant_ids` memoizes its result for the
transaction. Disabling a partner ends sessions whose `grant_ref` is
`partners/<id>`. `reseller_support_authorizer` is generated only when
impersonation declares that kind.

Who holds a reseller permission, and the reseller role definitions, stay in the
authorization provider. The library does not depend on one.

## Alternatives considered

Leaving partners as app tables was rejected because billing and impersonation
would have no stable function to call.

## Consequences

Install `partners` only when the app has partners. With the block unset, no
partner SQL is generated.
