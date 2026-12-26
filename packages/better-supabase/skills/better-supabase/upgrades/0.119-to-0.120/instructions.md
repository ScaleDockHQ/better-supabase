---
from: "0.119"
to: "0.120"
breaking:
  approvals-tenant-scope: "Only active members of the request's organization can decide an approval."
  personal-api-key-scope: "A delegated token needs `api_keys.own` to list, revoke or rotate personal keys."
  oauth-client-scopes: "An OAuth client uses only the scopes that are mapped for it."
  custom-field-write-permission: "A field value on a record type without a `fields` permission needs its `write` permission."
codemods: []
---

# 0.119 to 0.120

The changelog does not mark this release as breaking. Each item can refuse a call that passed before.

## approvals-tenant-scope

Named users, delegates and team members outside the organization no longer
match. Set `blocks.approvals.options.externalApprovers` to `true` when people
outside it decide. A pending request is unique per organization, subject and
action.

## personal-api-key-scope

Add the scope to OAuth clients, agents and API keys that manage their user's
keys.

## oauth-client-scopes

Only when scopes are mapped. A raw permission scope, such as
`platform:user:manage`, no longer grants that permission. Map the client in
`authorization.delegation.clients` or `blocks.permissions.clients`, or give it
`true` for all its scopes.

## custom-field-write-permission

Grant `write` to the roles that fill the fields, or register a `fields`
permission on the record type. Release 0.123 extends this to types that
declare neither.
