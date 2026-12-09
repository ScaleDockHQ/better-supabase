---
"better-supabase": patch
---

With the contacts block installed, an order staff enter is now checked against the credit limit of the customer it is for. `fromLines`, `fromQuote` and `confirmDraft` (`order_from_lines`, `order_from_quote` and `confirm_draft_order`) compare the limit of the order's `party`, or else of the person whose user is `customerId`, with what that customer owes on open orders plus the new total. Over a `hard` limit they fail with `ORDER_CREDIT_LIMIT_EXCEEDED` unless the caller holds `orders.override_credit` or is the service role; a `soft` limit returns the overage in `warnings`. Before, only checkout checked a limit, so a staff order was never checked. A draft is checked when it is confirmed. Checkout still checks the shopper, and what a shopper owes now also counts open orders staff entered for their person. Run `better-supabase upgrade` to pick up the new order functions.
