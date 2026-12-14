---
"better-supabase": minor
---

E-invoicing reads Peppol Invoice Responses and Message Level Responses (`parseApplicationResponse`), builds a status timeline per invoice (`peppolTimeline`), applies a response to its delivery (`applyInvoiceResponse`) and accepts a received bill in one step (`acceptEInvoice`). OIN (scheme 0190) and GLN (scheme 0088) numbers are checked, `routingEndpoint` picks the participant id to route to, and `setEInvoiceEndpoint` refuses a wrong one. The invoices block adds a purchase inbox with signed per-organization addresses, an OCR port whose fields carry page, box and confidence evidence, multi-person approval with payment stages, and Dutch construction helpers for the G account split, man-day statements and the reverse charge text.
