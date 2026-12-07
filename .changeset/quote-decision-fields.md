---
"better-supabase": minor
---

`quotes.decide` takes `fields` for acceptance evidence, such as the terms version or a signature hash. List the columns your schema files add to `quotes` in the new `blocks.quotes.options.decisionFields`: `decide_quote` writes them in the same update as the status and `decidedAt`, so one audit entry, `quote.accepted` and `after_quote_accept` see them. Every answer writes every listed field, sending again clears them, published versions leave them out, and a key the option doesn't list answers `QUOTE_FIELD_UNKNOWN`. `decide_quote` gains a seventh argument, `fields jsonb default null`, and the six-argument signature is dropped. Run `better-supabase upgrade` and generate a migration.
