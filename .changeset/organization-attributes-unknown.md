---
"better-supabase": minor
---

Behaviour change: `create_organization` and `update_organization` refuse an `attrs` key that is neither an attribute column (`name`, `slug`, `options.attributes` or a column your schema files add) nor listed in the new `organizations.options.hookAttributes`, with `ORGANIZATION_ATTRIBUTE_UNKNOWN` and a message that names the keys. Before, such a key was dropped and the call reported success, so a setting without a column was never stored. Add the column, or list the key in `hookAttributes` when a `before_organization_*` hook reads it. With `fields`, `organizations.create` and `update` now take only `name`, `slug` and the schema's keys (`OrganizationAttributesOf`), so a misspelled attribute fails to compile.
