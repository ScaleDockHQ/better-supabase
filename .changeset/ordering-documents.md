---
"better-supabase": minor
---

Write purchase orders, order responses, despatch advices and catalogues as Peppol BIS 3 documents, and read a received order.

`toUblOrder`, `fromUblOrder`, `toUblOrderResponse`, `toUblDespatchAdvice` and `toUblCatalogue` join `better-supabase/e-invoicing`. A channel sends them with the new optional method `sendDocument`, which the eConnect channel has.

`fromUbl`, `parseApplicationResponse` and the offline validators now refuse a document with a document type declaration and one longer than 32 million characters.

They also refuse a document with a number, a date or a time of more than 64 characters, as `fromUblOrder` and `fromCii` do, because a sender could stall the reader with one very long amount. `parseMoney` refuses such a number too. The validators no longer slow down with the number of lines times the number of VAT breakdowns.
