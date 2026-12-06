# 1280: Upgrades start at 0.95, and removed names have no alias

- Status: accepted
- Date: 2026-12-06

## Context

ADR 0245 set the upgrade floor at 0.53. Since then the library collected the
same kind of weight again: about 110 block members tagged `@deprecated` with
"the alias stays until 0.70" (a release that shipped long ago) and 180 lint
suppressions for their own uses, 263 SQL module upgrade steps and table moves
for installs older than the current module versions, drop-old-function and
rename code rendered into every module file, 13 release codemods with their
helpers, the `config-moved` table, the `extraColumns` refusal map, ten
migration guides from 0.53 to 0.88, and three leftovers ADR 0245 already
named: the `bs_permission_cap` claim, the `canApprove` template and
`approvals.distinctApprover`. Every SQL module has the same `version` today as
it had in release 0.95.0, so no install at 0.95 or later needs any of the
steps. The consumers run 0.95 or later.

## Decision

This release upgrades from 0.95 only. An app on an older version upgrades to
0.95 first with that release's CLI (`npx better-supabase@0.95 upgrade`), then
to this one. Nothing keeps an alias, a shim or a compatibility switch.

Removed in this step:

- Every block member tagged for removal, with its suppressions. ADR 1077 wins
  for `list` itself: it stays as the capped convenience, so its `@deprecated`
  tags go and the member stays. `get` on shipments and dispatch returns a
  `not_found` error, the behavior `getOrNotFound` had, and `getOrNotFound`
  goes. The `shareMany` and `setMany` members ADR 1075 marked "removed in
  0.70" go.
- `LEGACY_PERMISSION_CAP_CLAIM` (`bs_permission_cap`), which `cap_allows`,
  `permissionCapOf` and the workflow editor's `runAs` warning still read, the
  `canApprove` template and `approvals.distinctApprover` with the doctor notes
  that reported them, the Vercel Sandbox `runtime` option and the WebMCP
  fallback to `navigator.modelContext`.
- Every SQL module upgrade step and table move before 0.95, and the code that
  dropped or renamed objects of older installs.
- The release codemods (`naming`, `extra-columns`, `owned-columns`, `config`,
  `blocks-list`, `record-types`, `table-tags`, `declared-rows`,
  `doctor-baseline`, `table-modules`, `account-calls`, `server-imports`,
  `generators`), `config-moved`, the `extraColumns` refusal message, doctor
  BS260, BS625 and BS626 (their codes stay reserved) and the migration guides
  before 0.95. `adopt-names`, `read-many`, `expire-tags` and
  `audit-statement` stay as tools: none of them is tied to a release.

`src/sql/upgrade-floor.ts` holds the module versions of 0.95.0. `upgrade` and
`upgrade --check` refuse an install below them with one error that names 0.95
as the minimum, instead of planning steps that no longer exist.

## Alternatives considered

Keeping the steps and codemods for installs nobody runs would repeat the cost
ADR 0245 removed once. A floor at an earlier release would keep upgrade steps
alive that no current module version needs.

## Consequences

The upgrade mechanism stays: a later release that bumps a module version adds
its step to `upgrades` again, and the floor moves only with a new ADR. The
`api/naming.json` rename table stays as the list of retired names that
`check-naming` keeps from coming back, and removed module symbols stay
reserved for doctor BS309. A consumer still on an older release has to take
two upgrades instead of one.
