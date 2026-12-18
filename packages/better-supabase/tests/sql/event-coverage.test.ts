import { describe, expect, it } from "vitest";

import { renderBlocks, SQL_MODULES } from "../../src/sql/index.ts";

/**
 * Declared event types whose literal is not in their own module's SQL: the
 * module builds the type from a verb at run time, or another module or the
 * client records it. The list only shrinks. A new declared event that nothing
 * records fails the test, and so does an entry that is recorded now.
 */
const NOT_LITERAL = [
  "audit: audit.revealed",
  // Recorded only with blocks.mfa.options.signInPolicies.
  "mfa: sign_in_policy.updated",
  "organizations: organization.role_added",
  "organizations: organization.role_removed",
  "attachments: object.uploaded",
  "teams: team.restored",
  "state-machine: *.status_changed",
  "state-machine: *.status_paused",
  "state-machine: *.status_resumed",
  "state-machine: *.status_flagged",
  "custom-fields: field_value.viewed",
  // Recorded only with blocks.imports.options.mappingProfiles.
  // Recorded only with blocks.imports.options.revert.
  "imports: import.reverted",
  "imports: import_mapping.created",
  "imports: import_mapping.updated",
  "imports: import_mapping.deleted",
  // Recorded only with blocks.imports.options.pulls.
  "imports: import_pull.failed",
  "imports: import_pull.recovered",
  "imports: import_pull.deleted",
  "subjects: subject.accessed",
  "calendar: calendar.updated",
  "bookings: booking.rescheduled",
  "bookings: booking.start_reminded",
  "approvals: approval_policy.created",
  "approvals: approval_policy.updated",
  "approvals: approval_policy.deleted",
  "access-requests: access_request.emergency_opened",
  "access-requests: access_request.emergency_reviewed",
  "catalog: product_variant.archived",
  "catalog: product_variant.restored",
  "catalog: listing.published",
  "catalog: listing.reserved",
  "catalog: listing.sold",
  // Recorded only with blocks.inventory.options.closedStatus.
  "inventory: purchase_order.closed",
  "drive: drive.download_blocked_changed",
  "drive: drive.created",
  "drive: drive.renamed",
  "drive: drive.archived",
  "drive: drive.restored",
  "drive: drive.purged",
  "drive: drive.shared",
  "drive: drive.unshared",
  "drive: drive.ownership_transferred",
  "drive: drive.connection_created",
  "drive: drive.connection_removed",
  "drive-files: drive_node.purged",
  "drive-files: drive_node.document_updated",
  "drive-files: drive_node.submitted",
  "drive-files: drive_node.released",
  "drive-files: drive_node.obsoleted",
  "drive-files: drive_node.reviewed",
  "drive-files: drive_node.review_requested",
  "orders: order.prepared",
  "orders: order.served",
  // Recorded only with blocks.forms.options.leads.
  "forms: form_submission.converted",
  "time-entries: timesheet.rejected",
  "pipelines: pipeline.stage_changed",
  "activities: activity.recorded",
  "activities: activity.transcribed",
  "activities: activity.summarized",
  "invoices: invoice.archived",
  "invoices: invoice.restored",
  // Recorded only with blocks.invoices.options.dunningEvidence.
  "invoices: invoice.reminder_sent",
  // Recorded only with blocks.invoices.options.standaloneApprovals.
  "invoices: purchase_invoice.submitted",
  "invoices: purchase_invoice.approved",
  "invoices: purchase_invoice.rejected",
  "invoices: purchase_invoice.withdrawn",
  "assets: asset.custody_changed",
  "assets: asset.hold_placed",
  "assets: asset.hold_started",
  "assets: asset.hold_ended",
  "assets: asset.hold_expired",
  "assets: asset.hold_released",
  "passes: pass.credit_used",
  "passes: pass.credit_refunded",
  "expenses: expense_report.rejected",
  "expenses: expense.created",
  "expenses: expense.submitted",
  "expenses: expense.rejected",
  "expenses: expense.reopened",
  "expenses: expense.reimbursement_reversed",
  "expenses: expense.withdrawn",
  "expenses: expense.purged",
  "shipments: shipment.return_received",
  "content: content_entry.publish_requested",
  "care-plans: care_plan.agreed",
  "cases: case_action.created",
  "inspections: inspection_finding.case_raised",
  // Recorded when invoices is installed, which payment batches need.
  "banking: payment_batch.created",
  "banking: payment_batch.posted",
  "banking: payment_batch.cancelled",
  "banking: payment_batch.status_changed",
  "banking: payment_batch_item.status_changed",
  // Recorded when dispatch is installed. The module render alone omits them.
  "maintenance: maintenance_plan.triggered",
  "maintenance: maintenance_plan.completed",
  // Recorded only with blocks.maintenance.options.workItems "tasks".
  "maintenance: maintenance_plan.task_opened",
  "maintenance: maintenance_plan.task_completed",
  "dam: dam_usage_right.expiry_notified",
  // Recorded when invoices is installed, which billing every period needs.
  "rentals: rental.invoiced",
  "rentals: rental.pickup_reminded",
  "rentals: rental.return_reminded",
  "subscriptions: subscription.access_granted",
  "subscriptions: subscription.access_revoked",
];

function unrecorded(): string[] {
  const missing: string[] = [];

  for (const module of Object.values(SQL_MODULES)) {
    const types = Object.keys(module.names?.events ?? {});

    if (types.length === 0) {
      continue;
    }

    const sql = renderBlocks(["audit", "outbox", module.name], {})
      .filter((file) => file.module === module.name)
      .map((file) => file.contents)
      .join("\n");

    for (const type of types) {
      if (!sql.includes(`'${type}'`)) {
        missing.push(`${module.name}: ${type}`);
      }
    }
  }

  return missing;
}

describe("declared event types", () => {
  it("are recorded by their module's SQL, except the known gaps", () => {
    expect(unrecorded()).toEqual(NOT_LITERAL);
  }, 90_000);
});
