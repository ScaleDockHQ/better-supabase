# 1323: Memberships keep their user and organization, and clients insert one only with a named key

- Status: accepted
- Date: 2026-12-08
- Summary: Memberships keep their user and organization: clients never move one, insert one only with a named insert key, and the guarding trigger carries a guards comment for BS213

## Context

The organizations block guards the memberships table with a trigger that
checks client writes (made as `anon` or `authenticated`) against the role
ceiling. It returned early unless the role or the suspension column changed.
The block grants clients no write on its own memberships table, but an app
that adopts the table often adds an update policy for members who may manage
other members. Through that policy a client could set `user_id` to another
user, handing a membership and its role to someone never invited, or set the
organization column to another organization where the same policy lets them
write. A client insert passed the same way, past the invitation flow.

## Decision

The block checks a membership's identity in both `assignmentGuard` modes. In
`module` mode the checks run first in the role guard's trigger, so the table
gains no row trigger. In `external` mode, where the role guard is removed, a
trigger of its own, `guard_membership_identity`, runs them. For a client write
the checks refuse any insert
(`ORGANIZATION_MEMBER_INSERT`) and an update that changes the user or the
organization column (`ORGANIZATION_MEMBER_IDENTITY`). Writes made by the
service role, a direct admin connection or a `security definer` function pass,
so invitation acceptance, the organization functions and an app's own definer
functions keep working.

Refusing every client insert would break an app whose insert policy lets an
admin seat an existing user directly. Such an app names an optional insert key,
`permissions.insertMember` (tenant) or `insertMemberPlatform` (platform), read
through `ctx.namedKey`, so the block config or the provider's `actionKeys` can
name it. A client insert then passes when the caller holds the tenant key for
the inserted row's own organization, checked through the block's tenant `can`
path, or the platform key. The user column is not restricted further, so the
key holder seats someone else by design, but a caller who holds nothing in the
target organization can't seat themselves there. In `module` mode the role
ceiling still runs on the inserted row; in `external` mode the provider's
assignment trigger keeps deciding the role. With neither key named, the
rendered SQL refuses every client insert.

The trigger that runs the checks carries a `better-supabase:guards(...)`
comment naming the columns it guards, so doctor's BS213 counts those columns as
guarded.

## Alternatives considered

- A separate identity trigger in both modes. It adds a row trigger to every
  memberships table, and the generated SQL practice is that row triggers only
  go down. The role guard already runs for every client insert and update in
  `module` mode, so the checks cost nothing there.
- Only the role guard. The `external` mode drops that guard for a provider's
  assignment rules, and the identity rule is not the provider's to decide.
- Revoke column privileges on `user_id` and the organization column. A
  table-level grant from the app wins over a column revoke, and it would not
  stop inserts.

## Consequences

An app that moved memberships between users as `authenticated` has to move
that write into a `security definer` function. An app that inserted them as
`authenticated` names an insert key its admins hold, or moves the write into a
definer function or an invitation. An app trigger that refused those changes is
now redundant. The change ships in a minor release with an upgrade note.
