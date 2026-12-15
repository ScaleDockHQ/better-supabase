# 1338: Internal record shares add access and never cross tenants

- Status: accepted
- Date: 2026-12-09
- Summary: Internal record shares add read or write on one record to one member, never delete, and never cross tenants

## Context

Roles grant a permission key for a whole organization. Three things were
missing: one member needs one record without the role (a contractor on one
task), a share must never raise access beyond what the sharer holds, and it
must never leave its organization. `share-links` covers anyone with a link and
`guests` cover people outside the organization; nothing shared one record with
one member. Frappe DocShare grants read, write, share and submit per document
regardless of role, and its critics note that a share bypasses every other
check. Odoo combines global rules with AND and group rules with OR.

## Decision

The `record-shares` SQL module, a second module of the `permissions` block,
stores `record_shares` (tenant, subject type, record id, member, level `read`
or `write`, granter, expiry). A subject opts in with `permissions.share` on its
entity declaration (`tasks` sets it, with the new `tasks.share` key) or on
`recordTypes.<type>.permissions.share`. The module adds one permissive select
policy and one permissive update policy per opted-in table, each an index
condition on the id column over `shared_record_ids(type, level)`, an InitPlan
array. Delete has no share policy. The generated `bsb_tenant_scope_*`
restrictive policies stay on every table, so a share is ANDed with tenant
isolation like every other permissive policy.

Writes that run in security definer functions (`update_tasks`, archive,
assignees, lines) accept a write share through `ctx.scope.shared`, which
renders `false` without the module, so layouts without it keep their SQL.
Delete functions never call it.

A share is checked at four points: `share_record` needs the type's share key
and, for `write`, the key that changes the record; a trigger requires the
record to belong to the share's tenant and the member to belong to it, so the
service role is held to the same rule; every read joins the caller's current
memberships; expired shares count for nothing. Events `record_share.created`
and `record_share.revoked` carry the audit category `access`.

The module is opt-in twice: add `record-shares` to `blocks`, and it renders
nothing until a subject names a share key. It calls no authorization library
and works under every `permissions` model and provider.

## Alternatives considered

- Reuse `guest_grants` for members. Guests are never members, their actions
  are read, comment and upload, and a grant adds read through `portal_subjects`
  that no write path honors.
- One `shared` restrictive policy. A restrictive policy can only narrow, so a
  share could not add access.
- Put the table in the `permissions` module itself. Every adopter of
  `permissions` would then get the table and a new golden for every layout.
- A separate share key. `share_links` already reads a subject's `share` action
  as the right to share the record, so one key now covers both; creating a
  task share link needs `tasks.share` (the default member role holds it).

## Consequences

Sharing a task needs `tasks.share`, and creating a task share link now needs
it too. A write share lets a member change a record through the module's
functions; it does not lift a delete, an approval or a status guard that
checks another key. A record merged into another moves its shares. Shares
whose record was deleted stay as rows that match nothing until the member is
removed. Revisit if more block tables need write shares through functions not
yet routed through `ctx.scope.shared`, or if a share UI needs a per-record
"who can see this" listing for members without the share key.
