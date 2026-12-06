---
"better-supabase": minor
---

A provider's `permissionFilters` entry takes `tenantArgument`, the position of the argument that holds the tenant id. Doctor BS430 then accepts the call only when that argument is the shared function's own tenant parameter (`p_organization_id`, `_organization_id`, or `organization_id` written as `$1` or `function.organization_id`), and names the argument when it is a literal, a column, a subquery or another expression. BS430 also accepts an array literal of string keys at `keyArgument` (`array['a', 'b']` or `'{a,b}'::text[]`) when the entry's `permissions` lists every element, and each element joins the share key.
