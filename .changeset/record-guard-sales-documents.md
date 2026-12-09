---
"better-supabase": patch
---

Functions of the orders, invoices, expenses, quotes, promotions, tax, shipments and tills blocks that take a record's id now answer a caller who can't read that record's organization exactly as they answer for an id that doesn't exist, so no call tells a caller that an id exists in another organization. A caller who can read the record but lacks the write permission still gets the block's forbidden hint.

A caller without read access now gets these answers, with SQLSTATE `P0002`, where they used to get the block's forbidden hint with SQLSTATE `42501`:

- `ORDERS_ORDER_NOT_FOUND`: `confirm_draft_order`, `hold_order`, `release_order_hold`, `create_fulfillment`, `request_return`, `create_refund`. `ORDER_NOT_FOUND`: `set_order_variant`, `select_order_variant`, `list_order_variants`. `ORDERS_FULFILLMENT_NOT_FOUND`: `ship_fulfillment`, `deliver_fulfillment`, `cancel_fulfillment`. `ORDERS_RETURN_NOT_FOUND`: `receive_return`, `reject_return`. The order's own customer still reaches `request_return`.
- `INVOICE_NOT_FOUND`: `clone_invoice`, `list_invoice_dunning_history`. `INVOICE_DUNNING_RUN_NOT_FOUND`: `list_invoice_dunning_run_items`.
- `QUOTE_NOT_FOUND`: `clone_quote`.
- `EXPENSE_REPORT_NOT_FOUND`: `create_expense_line`, `submit_expense_report`, `reimburse_expense_report`, `cancel_expense_report`. `EXPENSE_LINE_NOT_FOUND`: `update_expense_line`, `delete_expense_line`. A caller sees a report they own, or any report with `expenses.read`, as the reports' select policy already decides.
- `PROMOTIONS_NOT_FOUND`: `set_promotion_active`, `create_promotion_codes`.
- `TAX_RETURN_NOT_FOUND`: `file_tax_return`.

These now return as they do for a missing id, where they used to raise the block's forbidden hint: `delete_shipping_rate`, `delete_promotion`, `delete_promotion_code` and `delete_intrastat_line` return false, and `get_till` returns null. No option or signature changes.
