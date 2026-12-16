---
"better-supabase": minor
---

**Breaking:** a payment of an order is `cancelled`, spelled as every other status. `better-supabase upgrade` renames the stored rows. Rename it where you compare it:

| Old                               | New                                |
| --------------------------------- | ---------------------------------- |
| `payment.status === "canceled"`   | `payment.status === "cancelled"`   |
| `values.payments.status.canceled` | `values.payments.status.cancelled` |

`OrderPayment.status` has the new type `OrderPaymentStatus`. `recordPayment` and the provider adapters keep `canceled`, which is what Stripe sends.

An app with its own payments table that stores `canceled` keeps it with `blocks.orders.values.payments.status: { cancelled: "canceled" }`.
