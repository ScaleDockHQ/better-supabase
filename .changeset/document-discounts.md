---
"better-supabase": minor
---

Promotions can discount whole quotes and invoices. Set `blocks.promotions.options.documents` to `["quote", "invoice"]` and the promotions client gains `setDocumentDiscounts`, `applyDocumentCode`, `removeDocumentCode` and `listDocumentDiscounts`: percentage or fixed discounts on the whole document, by hand or from a promotion code, which the document's totals take off before tax and spread over its tax rates. A code checks the promotion's dates, usage limits, currency, minimum subtotal and stacking, writes a redemption bound to the document (`promotion_redemptions.document_type` and `document_id`, with `order_id` now nullable) and gives the use back when it is removed. Sent quotes and issued invoices refuse discount changes. The promotions module moves to version 3; without the option nothing changes.
