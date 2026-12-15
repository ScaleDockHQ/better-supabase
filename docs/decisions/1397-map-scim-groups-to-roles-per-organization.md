# 1397: Map SCIM groups to roles per organization

- Status: accepted
- Date: 2026-12-15

## Context

`scim_group_role(display_name)` was compiled from `groupRoles` in the config. The
same names counted in every organization, and a group named like an assignable
role granted that role without any setting. Whoever could name a group `Admin`
in an identity provider made its members admins.

## Decision

`scim_group_roles` holds one row per SCIM group: the group, its tenant and the
role. `update_scim_group_role(tenant, group_id, role)` writes it. The caller
needs `sso.manage` and must be allowed to assign the role, and the function
updates the membership of everyone in the group. `scim_group_role(tenant,
group_id)` reads it.

Matching by name is opt-in: `groupRolesByName: true` applies `groupRoles` and the
role names to a group without a mapping. `groupRoles` without that flag is an
error at generation time, because ignoring it would take roles away in silence.

The upgrade from version 3 turns every role a group has now into a mapping, so
no member's role changes.

## Alternatives considered

- **Match by name per organization.** A renamed group would lose or gain a role,
  and the group's id is stable.
- **Keep matching by name on by default.** The safe choice would then need a
  setting that nobody looks for.

## Consequences

A new group grants `defaultRole` until an admin maps it. Apps need a screen for
the mapping, or `groupRolesByName: true`.
