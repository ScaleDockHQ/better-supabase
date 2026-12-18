---
"better-supabase": minor
---

Replace legacy purchase invoice approval levels with locked-draft `approvals`
requests, share policy resolution across previews and block-filed approvals, and
add `PaymentProviderV3` with Stripe Connect scoping, fees, Accounts v2 thin
webhooks, refund/mandate/payout reconciliation and iDEAL mandate setup.

### Breaking changes

- **Invoices**: removed the `invoice_approval_levels` and `invoice_approvals`
  tables, the six legacy SQL functions (`set_invoice_approval_levels`,
  `list_invoice_approval_levels`, `approve_purchase_invoice`,
  `purchase_invoice_approval_status`, `purchase_invoice_approval_statuses`, and
  `invoice_approval_state`), the legacy client methods (`setApprovalLevels`,
  `approvalLevels`, `approvePurchaseInvoice`, `approvalStatus`,
  `approvalStatuses`), the `approvalStatus` field on `OpenItem`, and the
  `invoice.approved` event.
- **Invoices**: replaced with `standaloneApprovals`, `approvalRequired`, and
  `policy` options on the `invoices` module, `submit_purchase_invoice` /
  `withdraw_purchase_invoice` (`submitPurchaseInvoice` /
  `withdrawPurchaseInvoice`), and the `purchase_invoice.submitted`,
  `purchase_invoice.approved`, `purchase_invoice.rejected`, and
  `purchase_invoice.withdrawn` events.
- **Payments**: `stripePayments()` now returns `PaymentProviderV3`
  (`apiVersion: 3`) with `stripeAccount` scoping, `applicationFeeAmount`,
  `refundApplicationFee`, `completeMandateSetup`, and `MandateSetupMethod`
  (`"sepa_debit" | "ideal"`). `PaymentProvider` (v1) and `PaymentProviderV2`
  (v2) are unchanged.

### Purchase approval cutover checklist

1. Freeze writes to `set_invoice_approval_levels` and
   `approve_purchase_invoice`.
2. Archive existing rows from `invoice_approval_levels` and `invoice_approvals`
   for audit retention.
3. Verify no issued or partially paid purchase invoices still have pending
   decisions under the old levels; resolve them before running the cutover
   migration. Existing invoice numbers, ledger postings, and payment batches are
   preserved.
4. Convert each legacy level row into an `approval_policies` row for
   `subject_type = 'purchase_invoice'`, `action = 'approve'`, using named-user
   UUIDs (`approvers.users`), inclusive minor-unit `amount >= min_amount`
   conditions, and optional `currency` / `legalEntityId` conditions. Because old
   entity-specific level lists replaced organization-wide lists while new
   policies stack, exclude overridden `legalEntityId` values from the
   organization-wide policy conditions.
5. Verify parity with `approval_requirement` before enabling writes on the new
   flow.
