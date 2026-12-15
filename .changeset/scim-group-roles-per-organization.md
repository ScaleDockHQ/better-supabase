---
"better-supabase": minor
---

**Breaking:** a SCIM group grants the role its organization maps it to, not the role its name matches.

Admins map groups with `listGroupRoles` and `updateGroupRole` (`createSso`). `better-supabase upgrade` turns every role a group has now into a mapping, so nobody's role changes. A new group grants `defaultRole` until it is mapped.

To keep matching by name, set `groupRolesByName: true`. A config with `groupRoles` needs it: without the flag, generating the SQL fails with a message that says so.

| Old                             | New                                 |
| ------------------------------- | ----------------------------------- |
| `scim_group_role(display_name)` | `scim_group_role(tenant, group_id)` |
| `groupRoles: { … }`             | `groupRolesByName: true` with it    |
