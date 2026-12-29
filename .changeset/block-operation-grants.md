---
"better-supabase": patch
---

Signed-in users and the service role can run `decide_coverage`, `redecide_coverage` and `change_subscription_quantity` through an `api` schema. The three functions had no grants, so `blocks.contracts.api` and `blocks.subscriptions.api` rendered no wrapper for them, and `contracts.decide_coverage`, `contracts.redecide_coverage` and `subscriptions.change_quantity` failed with "Could not find the function".

With the grants they also follow the rules of every other function users can run:

- The `anon` role can't run them. The caller still needs `contracts.manage` or `subscriptions.manage`.
- A read-only session is refused with `ACTOR_READ_ONLY`.
- An agent or OAuth client acting for a user can't run `decide_coverage` and gets `ACTOR_APPROVAL_FORBIDDEN`, as with every function whose name starts with `decide_`.

Run `better-supabase upgrade` and generate a migration to get the grants.
