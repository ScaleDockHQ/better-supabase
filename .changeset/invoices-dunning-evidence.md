---
"better-supabase": minor
---

The invoices block takes `dunningEvidence: true`: the dunning history keeps the recipient, subject, provider message id, attachments, metadata and sender of each reminder, and `recordReminder` records a reminder the app sent itself, moving the invoice to the level it stands for so the dunning run sends only later levels. It records `invoice.reminder_sent`.
