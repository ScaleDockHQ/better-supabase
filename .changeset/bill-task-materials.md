---
"better-supabase": minor
---

The invoices block adds `invoice_task_materials(invoice, task, line_ids)` when the tasks block is installed: it copies a work item's billable, uninvoiced, priced material lines onto a draft sales invoice and marks each one invoiced with its invoice line id, all or nothing. Invoice lines can also opt in to a `discount_kind` column (`percentage` or `fixed`) through `columns.lines.discountKind`, which `set_invoice_lines` writes and `fromQuote` carries from the quote line. `invoices` goes to version 6.
