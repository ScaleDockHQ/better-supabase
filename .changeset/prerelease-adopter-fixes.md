---
"better-supabase": patch
---

Fixes from an adopter upgrade to 0.100.

- The impersonation 3 to 4 upgrade step now replaces `bsb_support_sessions_ended_by_check`, the name the module gives the check, so `grant_revoked` is accepted after the upgrade migration alone and no second `ended_by` check is left. A database that ran the 0.100 step keeps a stray `support_sessions_ended_by_check`; drop it with `alter table better_supabase.support_sessions drop constraint if exists support_sessions_ended_by_check`.
- `reportable_usage` reads each tenant's Stripe customer from the managed `billing` block's `billing_customers` when the `entitlements` module is not installed, so `reportUsageToStripe` needs no `customers` callback and no longer answers `USAGE_TENANTS_REQUIRED` there. The usage block now integrates `billing`.
- When the `customers` callback of `reportUsageToStripe` throws, the run skips those tenants and counts them in `customerErrors` instead of failing.
- `blocks.quotes.options.decisionFields` takes a `not null` column that has a default: a decision that leaves it out, the customer's own answers and a new send reset it to that default. A `not null` column without a default still fails the render, and the error for a column the schema files don't add now says that a quotes table the app creates must list it in its `@bsb fields` comment.
- The billing contract checks take their keys through `blocks.billing.permissions` and the authorization provider's `actionKeys` (`offerContract`, `acceptContract` and `commissionStatus`), like every other block permission. With a provider that has its own permission catalog, map those three actions, or add `billing.contracts.offer`, `billing.contracts.accept` and `billing.commission.status` to the catalog, before you run `upgrade` with `blocks.billing.options.contracts` or `partnerCommission` set. `contracts.offerPermission`, `contracts.acceptPermission` and `partnerCommission.statusPermission` still win.
