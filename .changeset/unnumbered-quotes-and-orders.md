---
"better-supabase": minor
---

Quotes and orders without a number, such as the rows of a template, can be read and updated. `quotes.update`, `get` and `page` failed with "quote number is missing" after the write, `orderPage` and `board` failed on the first order without a number, and `getOrder` returned the text `"null"`. The types now say so: `Quote.number` and `Quote.identifier` are optional, and `number` on `Order`, `OrderSummary` and `OrderStatusCard` is `string | null`. Check them before you show one.
