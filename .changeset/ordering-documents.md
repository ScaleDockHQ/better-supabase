---
"better-supabase": minor
---

Write purchase orders, order responses, despatch advices and catalogues as Peppol BIS 3 documents, and read a received order.

`toUblOrder`, `fromUblOrder`, `toUblOrderResponse`, `toUblDespatchAdvice` and `toUblCatalogue` join `better-supabase/e-invoicing`. A channel sends them with the new optional method `sendDocument`, which the eConnect channel has.

`fromUbl`, `parseApplicationResponse` and the offline validators now refuse a document with a document type declaration and one longer than 32 million characters.
