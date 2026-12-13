# @better-supabase/mollie

A [better-supabase](https://bettersupabase.com) payment provider for the Mollie Payments API v2: iDEAL, Wero, Bancontact, cards and SEPA Direct Debit, refunds, mandates, recurring charges and webhooks.

It implements `PaymentProviderV2` from `better-supabase/commerce`, so the `payments`, `orders` and `donations` blocks take it where they take `stripePayments()`.

```ts
import { molliePayments } from "@better-supabase/mollie";

const provider = molliePayments({
  apiKey: process.env.MOLLIE_API_KEY,
  webhookUrl: "https://example.com/hooks/mollie/<secret>",
  method: ["ideal", "bancontact", "creditcard"],
});
```

The package is private until publishing is enabled for the `@better-supabase` npm scope (ADR 1394). The full guide is at <https://bettersupabase.com/docs/blocks/mollie>.
