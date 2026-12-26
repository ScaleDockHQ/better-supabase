---
"better-supabase": minor
---

A kind of link in `blocks.relations.options.kinds` can name its own permission
keys with `permissions: { read, manage }`. `link` and `unlink` check the kind's
`manage` key, and the select policy checks its `read` key. A kind without them
keeps `relations.read` and `relations.manage`.

The `represents` kind that `contacts` contributes now needs `contacts.read` and
`contacts.write` (or the keys you set for those actions) instead of the
relations keys. A role that only holds `relations.manage` can no longer add or
remove representatives, and the default member role, which holds
`contacts.write`, now can. Run `better-supabase upgrade` and apply the schema
change.
