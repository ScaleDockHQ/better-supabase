# 1300: Partners read tenant metadata, not tenant tables

- Status: accepted
- Date: 2026-12-07
- Summary: Partners read a fixed tenant metadata set through `partner_tenants`, never a branch on a tenant table

## Context

A policy branch on `organizations` that calls `partner_tenant_ids` is true for
the whole row. Every column of that table, and any tenant table that copies
the branch, becomes visible to the partner. Partner staff need the tenant's
name, slug and billing status. They do not need the tenant's data.

## Decision

`better_supabase.partner_tenants(permission)` is security definer and returns
a fixed column set: `id`, `name`, `slug`, `partner_id`, `created_at`,
`disabled_at`, plus `plan` and `status`. Those two come from
`billing_subscriptions` when billing stores subscriptions in that table, and
are null otherwise. It reads
`partner_tenant_ids(permission)` and adds no branch to a tenant table's
policy. Tenant data tables must not call `partner_tenant_ids` or `partner_can`.

Doctor check BS119 flags either call in a policy on any table other than
`partners`, `partner_members` or `partner_scopes`.

## Alternatives considered

A column grant on `organizations` still needs a policy that names the partner,
and a later column added to the table is granted with the table. A view owned
by the caller and protected only by a policy on the view can be replaced by a
policy on the base table that the partner can satisfy.

## Consequences

An install that does not add the `partners` block is unchanged. A partner
page selects `partner_tenants()`. A policy that reaches for the helper on a
tenant table fails doctor instead of shipping.
