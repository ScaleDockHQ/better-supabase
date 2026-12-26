---
from: "0.116"
to: "0.117"
breaking:
  purchase-invoice-approvals: "Purchase invoice approval levels are replaced by the approvals block."
  stripe-payments-v3: "`stripePayments()` returns a version 3 provider."
codemods: []
---

# 0.116 to 0.117

## purchase-invoice-approvals

Gone: the tables `invoice_approval_levels` and `invoice_approvals` with their
six functions, the client methods `setApprovalLevels`, `approvalLevels`,
`approvePurchaseInvoice`, `approvalStatus` and `approvalStatuses`,
`approvalStatus` on `OpenItem`, and the event `invoice.approved`. Use
`submitPurchaseInvoice` and `withdrawPurchaseInvoice`, the invoices options
`standaloneApprovals`, `approvalRequired` and `policy`, and the events
`purchase_invoice.submitted`, `.approved`, `.rejected` and `.withdrawn`.

An app that used the levels does this before the migration, in this order:

1. Stop writes to `set_invoice_approval_levels` and
   `approve_purchase_invoice`.
2. Archive the rows of both tables for audit retention.
3. Resolve every purchase invoice that still waits for a decision.
4. Turn each level into an `approval_policies` row with
   `subject_type = 'purchase_invoice'`, `action = 'approve'`, the users in
   `approvers.users` and an `amount >= min_amount` condition in minor units.
   Old entity levels replaced the organization's levels and new policies add
   up, so exclude those `legalEntityId` values from the organization's policy.
5. Compare the result with `approval_requirement` before you open the new flow.

## stripe-payments-v3

Code that types the result as `PaymentProviderV2` uses `PaymentProviderV3`. In
0.118 that type is called `PaymentProvider`, so use that name when you go
further.
