---
from: "0.111"
to: "0.112"
breaking:
  problem-details-answers: "More handlers answer a problem document, and JSON times end in `Z`."
  person-only-functions: "77 functions that sign, pay, post or refund refuse agents and OAuth clients."
  json-ld-graph: "`jsonLdScript` with a list writes one object with `@graph`."
  mcp-tool-permission: "`registerTool` on a `withBetterSupabaseMcp` server needs a `permission`."
  critical-observation-alerts: "A critical observation alerts once its result is reported."
  openapi-3-2: "OpenAPI documents render as 3.2 by default."
  pass-holder-email: "`passes.holder_email` holds lower case only."
  basis-points: "Percentages of billable-time, sick-leave, bookings and sla are basis points."
  ratelimit-header: "The `RateLimit` header renames `r` to `a` and `t` to `w`."
  scim-group-roles: "A SCIM group grants the role it is mapped to, not the role its name matches."
  xaf-4: "`xafAdapter()` writes XAF 4.0 by default."
  ubl-spec-pin: "`SPEC_PINS.ubl` is the newest release `fromUbl()` reads, not what `toUbl()` writes."
  warranty-asset-optional: "`assetId` of a warranty claim can be null."
codemods: []
---

# 0.111 to 0.112

## problem-details-answers

Run `better-supabase gen` to rewrite the generated routes, then change clients
that read these:

| Before                                                                 | After                                                                  |
| ---------------------------------------------------------------------- | ---------------------------------------------------------------------- |
| `{ "error": "no_organization" }` from a generated list or export route | 403 with `code: "TENANT_REQUIRED"`                                     |
| `{ "issues": [...] }` at 400 from a generated list route               | 400 with `code: "LIST_QUERY_INVALID"`, and `issues` and `errors` in it |
| Text or `{ "error": "..." }` from a webhook, worker or RPC handler     | a problem with the same status; read `code` or `detail`                |
| A 403 from `authorizeSkill` as text                                    | 403 with the JSON-RPC error `-32000`                                   |
| `2026-01-05T09:00:00+00:00` for a `timestamptz`                        | `2026-01-05T09:00:00Z`                                                 |
| Cookie `bsb-primary-until`                                             | `__Host-bsb-primary-until`                                             |
| A `bsb.route()` answer without `Cache-Control` could be cached         | it can't; set your own `Cache-Control` on a public answer              |

## person-only-functions

Calls such as `sign_signature`, `create_refund`, `void_invoice` and
`post_payment_batch` fail with `ACTOR_APPROVAL_FORBIDDEN` for a caller with an
`act` or `client_id` claim, support sessions included. Let the person do the
step, or run it on the server with the service role after an approval.

## json-ld-graph

Change code and tests that parse the script's text to read `@graph`.

## mcp-tool-permission

| Before                                                                         | After                                                                                   |
| ------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------- |
| `registerTool(name, { description }, cb)`                                      | add `permission: "<key>"` and an `authorizer` on `createMcpAuth`, or `permission: null` |
| `withBetterSupabaseMcp(protect(server), auth)` around an authorization library | `withBetterSupabaseMcp(protect(server), auth, { permissions: "server" })`               |

A tool without the key throws. An agent token reaches only the tools in
`act.tools`; any other answers `AGENT_TOOL_NOT_DELEGATED`.

## critical-observation-alerts

Nothing goes out for a reading that is `registered` or `cancelled`. An
integration that alerted on `registered` has to send the result.

## openapi-3-2

Pass `version: "3.1"` to `api.openapi()` or `createOpenApi()`, or set it on the
output in `api.specs`, when a consumer reads only 3.1. Run
`better-supabase spec emit` and commit the result.

## pass-holder-email

`upgrade` lowercases the stored values and adds the check. Code that writes the
table itself has to lowercase the address.

## basis-points

`better-supabase upgrade` multiplies the stored values by 100 and renames the
columns. Do the same in code:

| Block         | Old                                                              | New                                  |
| ------------- | ---------------------------------------------------------------- | ------------------------------------ |
| billable-time | `percent` on charge rules and `fireCharges`                      | `thresholdBps`                       |
| billable-time | `billing_charge_rules.percent`, `generate_charges.percent`       | `threshold_bps`                      |
| sick-leave    | `percent` on `report`, `update`, cases and events                | `absenceBps`                         |
| sick-leave    | `sick_leave_cases.percent`, `sick_leave_updates.percent`         | `absence_bps`                        |
| bookings      | `autoConfirmPercent`, `booking_policies.auto_confirm_percent`    | `autoConfirmBps`, `auto_confirm_bps` |
| sla           | `warnAtPercent`, `sla_policies.warn_at_percent`                  | `warnAtBps`, `warn_at_bps`           |
| sla           | escalation `at`, event `atPercent`, `sla_escalations.at_percent` | `atBps`, `at_bps`                    |

If one of these tables is your own, convert its column before you upgrade.

## ratelimit-header

Change clients that parse the header. `RateLimit-Policy` and `Retry-After` stay.

## scim-group-roles

`upgrade` turns today's roles into mappings, so nobody's role changes. A new
group grants `defaultRole` until an admin maps it with `updateGroupRole`. A
config with `groupRoles` fails until it also sets `groupRolesByName: true`,
which keeps matching by name. `scim_group_role(display_name)` is now
`scim_group_role(tenant, group_id)`.

## xaf-4

A 4.0 export needs `company.country` and `company.taxId` and throws
`AUDIT_FILE_INVALID` without them. `xafAdapter({ version: "3.2" })` keeps the
old file.

## ubl-spec-pin

Code that read `SPEC_PINS.ubl` as the version of an invoice reads
`SPEC_PINS.ublEn16931`.

## warranty-asset-optional

Handle `null` where code reads `claim.assetId` or the `warranty_claim.*` event
data.
