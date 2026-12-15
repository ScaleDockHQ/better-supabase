# 1354: Approval policies are tested with probes and overdue requests are digested

- Status: accepted
- Date: 2026-12-10
- Summary: Approval policies are dry-run over named probes, and overdue requests are digested per approver

## Context

An approval policy can leave a request with nobody to decide it: a step names a
role with no members, an approver left the organization, or a delegation loops.
The request then waits until it expires. Business Central answers this with an
Approval User Setup Test report and a Send Overdue Approval Notifications job.
The `approvals` block had steps, delegation, expiry and reminders, but no dry
run and no per-approver overdue list.

## Decision

`approvals_policy_test(tenant, subject_type, action, probes)` is a read-only
function that needs `approvals.manage`. Policies here have conditions, not amount
bands, so a probe is a payload the caller names (`{ label, payload }`, lowest
band first). Each probe resolves the effective policy through
`approval_effective_policy`, and each step is checked through a shared lookup,
`approval_step_users`, that lists the users a step's approvers object names. It
reports six finding kinds: `no_eligible_approver`, `approver_not_member`,
`approver_lacks_permission` (no `approvals.read`), `limit_inversion` (a higher
probe needs fewer steps), `delegation_cycle` and `expired_delegation`. A manager
or decider step counts as satisfiable. Delegations are per request in this
block, so the cycle and expiry findings read pending requests.

`approval_overdue_digest` lists pending requests older than an interval once per
approver, delegates included and deciders excluded. `send_approval_digest`
notifies each approver once a day and is a daily housekeeping job.

## Alternatives considered

- Derive amount bands from the policy conditions. Rejected: a condition tree can
  test any payload path, so the bands the owner cares about are theirs to name.
- Standing delegations with an end date. Rejected for now: the block delegates
  per request, so an "expired delegation still in use" is read as an expired
  request that still waits on a delegate.
- Copy the approver's own approver and the requesters as Business Central does.
  Rejected: it needs a per-approver escalation chain the block does not model.

## Consequences

An owner can check a policy change before it strands a request. The probes must
be listed in band order for the inversion check. The digest reads each pending
request, so its `max_requests` cap bounds a nightly run. The permission check
for read access uses the access model's holder list, so it is skipped under a
provider that lists none.
