---
"better-supabase": minor
---

Breaking: two deprecated options are removed.

| Removed                                                                                    | Use instead                                                                                                |
| ------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------- |
| `reportUsageToStripe({ eventName })`                                                       | `eventNames: { meter: "stripe_event_name" }`, which also filters the meters in the database                |
| `reportUsageToStripe({ customer })`                                                        | `customers: async (organizationIds) => new Map(...)`, one call for every tenant                            |
| `options.auditCategory` on `organizations`, `organizations-suspension` and `impersonation` | `blocks.audit.options.values.category`, which maps each shared category such as `security` or `membership` |

A config that still sets `auditCategory` fails with a message that names the replacement. The support session entries already use the `security` category, so `impersonation: { options: { auditCategory: "security" } }` can be deleted without a mapping.
