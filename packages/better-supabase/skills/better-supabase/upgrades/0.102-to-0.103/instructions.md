---
from: "0.102"
to: "0.103"
breaking:
  block-permission-keys: "48 checks in 22 blocks now read the authorization provider's key."
  membership-client-writes: "The organizations block refuses membership inserts and moves by a client."
codemods: []
---

# 0.102 to 0.103

The changelog does not mark this release as breaking. Both changes can still alter who passes a check.

## block-permission-keys

Only for apps with an authorization provider that names `actionKeys.blocks`.
The order is `blocks.<name>.permissions`, then the provider's key, then the
block's fallback. The change can let more or fewer people pass, so look before
you rewrite the files:

1. With the new package installed, and before `upgrade` or `gen`, run
   `better-supabase doctor --only BS251`. It names each function or policy with
   the old and the new key and needs no database.
2. For each finding, grant the new key to the roles that keep the action, or
   set the old key in `blocks.<name>.permissions`.
3. Run `better-supabase upgrade`, then `better-supabase doctor`. BS427 lists
   config entries that only repeat the provider's key; delete them.
4. If a policy engine generates your grants, generate them again and run the
   pgTAP suite.

## membership-client-writes

An insert as `anon` or `authenticated` fails with
`ORGANIZATION_MEMBER_INSERT`, and moving a row to another user or organization
with `ORGANIZATION_MEMBER_IDENTITY`. Invitations, the block's functions and
your own `security definer` functions keep working. An app that writes the
memberships table from a client does one of these:

- name an insert key: `permissions.insertMember` or `insertMemberPlatform`;
- move the write into a `security definer` function;
- seat the member through an invitation.
