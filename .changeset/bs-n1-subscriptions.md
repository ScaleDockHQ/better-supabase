---
"better-supabase": minor
---

New `subscriptions` block for a business that sells on repeat to its own customers. Plans bill every N weeks, months or years, and a billing run creates one invoice per period through the invoices block, once however often it runs. It prorates upsells by days, ends a plan on a date with a prorated final period, pauses and resumes, applies index corrections and previews a pro forma run that creates nothing. With a payments provider that takes saved methods, `collect` charges each invoice with retries and puts a subscription in exception when no try is left, and `metrics` reads MRR and retention. It is separate from `billing`, which bills the plans of the SaaS you build. ADR 1360 records the design.
