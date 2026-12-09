import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

describe("invoices of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["invoices"],
    // The rows go straight into the tables: the checks under test don't depend
    // on how an invoice was drafted or a dunning run started.
    setup: `  with row as (
    insert into better_supabase.invoices (tenant_id, title, currency)
    values ('${OTHER}', 'Invoice', 'EUR')
    returning id
  )
  insert into public.foreign_ids select 'invoice', id from row;
  with row as (
    insert into better_supabase.invoice_dunning_runs (tenant_id, as_of)
    values ('${OTHER}', current_date)
    returning id
  )
  insert into public.foreign_ids select 'run', id from row;`,
    read: "invoices.read",
    calls: {
      invoice: [
        "list_invoice_dunning_history($id)",
        "clone_invoice($id)",
        "approve_purchase_invoice($id)",
        "set_invoice_lines($id, '[]'::jsonb)",
      ],
      run: ["list_invoice_dunning_run_items($id)"],
    },
    // A reader may list the dunning history, and finds no invoice to approve.
    reads: new Set([
      "list_invoice_dunning_history",
      "list_invoice_dunning_run_items",
      "approve_purchase_invoice",
    ]),
    // The shared line-items setter answers a missing id with its own hint.
    missing: { set_invoice_lines: "P0002 LINES_RECORD_INVALID %" },
    forbidden: "42501 INVOICE_FORBIDDEN %",
  });
});
