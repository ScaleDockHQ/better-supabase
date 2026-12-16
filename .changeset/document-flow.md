---
"better-supabase": minor
---

**Breaking:** `document-links` is the one record of which document was made from which. Every conversion a block ships writes a link in its own transaction, `documentLinks.trace({ document })` follows a payment back to its invoice, order, quote and deal, and links have a `kind`: `copy` takes quantities and holds the source, `lineage` only records the origin. A trace holds only documents the caller can read.

Run `better-supabase upgrade` for `document-links`. It copies what `origin_type` and `origin_id`, the foreign keys, `invoice_line_sources` and the `created_from` relations hold. Those columns and relations stay, and are still written, for this release. An older order or invoice made from a quote has no quantities in its link, so it does not count against the quote's lines. An origin type that isn't written like a record type name (`^[a-z][a-z0-9_-]*$`) stays in its column only.

| Old                                                   | New                                                                               |
| ----------------------------------------------------- | --------------------------------------------------------------------------------- |
| `on` entry needed for `order`, `invoice` and `quote`  | every document type of an installed block is known; `on` overrides a setting      |
| cancelling an order or a quote with a live copy works | fails with `DOCUMENT_LINKS_LIVE`; `on: { quote: { cancel: false } }` turns it off |
| one open quantity per line                            | one per target type; `lines({ type, id, targetType })` reads one                  |
| `document_links.read` reads every link                | also takes the read permission of both document types                             |
| `get_document_lines(tenant, type, id)`                | `get_document_lines(tenant, type, id, target_type)`, the last one optional        |
| `link_documents(tenant, source, target, lines)`       | a last, optional argument `kind`                                                  |
| doctor `BS353`: a link needs the `relations` block    | a conversion needs `document-links`, which the presets add                        |
| `900_better_supabase_209_payments.sql`                | `900_better_supabase_193_payments.sql`, renamed by the upgrade                    |

The presets crm, helpdesk, commerce, erp, manufacturing, marketplace, people, psa, ats, invoicing, field-service and pos install `document-links`, and commerce and pos also `relations`. An existing config doesn't change; `better-supabase add document-links` adds it.
