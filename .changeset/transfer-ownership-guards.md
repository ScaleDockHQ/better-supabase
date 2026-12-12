---
"better-supabase": minor
---

The organizations block can restrict `transfer_ownership`. `options.transferOwnershipRoles` lists the roles the new owner must already hold, such as `["admin"]`, and refuses anyone else with `ORGANIZATION_NEW_OWNER_ROLE`. `options.transferOwnershipSignedInWithin`, a positive interval such as `"10 minutes"` that `gen` checks, requires the caller's newest `amr` timestamp to fall inside it and otherwise fails with `ORGANIZATION_REAUTHENTICATION_REQUIRED` (SQLSTATE `28000`). Both are enforced in SQL, so a direct call through the Data API can't skip them. `transfer_ownership` and `transfer_ownership_for` also call a `before_ownership_transfer(organization, new_owner, former_role)` hook before they change any membership. `transfer_ownership_for` deliberately skips both guards. The client now maps SQLSTATE class `28` to an `unauthorized` error that keeps the domain code in `hint`.
