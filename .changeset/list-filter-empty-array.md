---
"better-supabase": patch
---

A block list filter that reads one value, such as `subjectId` on `page_invoices`, `from` and `to` on the calendar and bookings lists, or a flag such as `includeArchived`, now treats an empty list (`[]`) as not set, as the filters that take several values already did. Before, `{ subjectId: [] }` filtered on the text `[]` and returned no rows, and a date filter of `[]` raised an invalid date error. The block SQL modules change; run `better-supabase upgrade` to pick up the new list functions.
