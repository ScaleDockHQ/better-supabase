---
from: "0.100"
to: "0.101"
breaking:
  mcp-default-features: "The Supabase MCP handler turns on three feature groups by default."
  tenant-policy-array-form: "Tenant policies read `= any(array(select ...))` and need an index on the tenant column."
  usage-and-audit-options: "`reportUsageToStripe` and `auditCategory` lose their deprecated options."
  bucket-root: "`list` and `sweep` of a bucket refuse the bucket root."
codemods: []
---

# 0.100 to 0.101

## mcp-default-features

`supabaseMcpHandler` and `supabaseMcp()` enable only `database`, `debugging`
and `docs` when `features` is unset. If a client uses a tool from another
group, name the groups in `features`. Generated `<table>_list` tools return at
most 100 rows and 32,768 bytes (`listBudget`) and say so in `truncated`.

## tenant-policy-array-form

The rows each role reads do not change. On a table without an index that leads
with the tenant column the policy scans the table.

1. Run `better-supabase doctor --only BS247` and add the index it names for
   each app table.
2. Run `better-supabase upgrade`, then generate the migration. It recreates the
   policies, and each one takes a short exclusive lock, so apply it in a quiet
   window on large tables.

## usage-and-audit-options

| Removed                                                                                 | Use                                                                            |
| --------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| `reportUsageToStripe({ eventName })`                                                    | `eventNames: { meter: "stripe_event_name" }`                                   |
| `reportUsageToStripe({ customer })`                                                     | `customers: async (organizationIds) => new Map(...)`, one call for all tenants |
| `options.auditCategory` on `organizations`, `organizations-suspension`, `impersonation` | `blocks.audit.options.values.category`                                         |

`impersonation: { options: { auditCategory: "security" } }` can go without a
replacement, because its entries already use that category.

## bucket-root

Pass `root: true` where the root is meant. Both return objects in byte order of
the full path, so check code that depends on the old order. A stream or untyped
Blob passed to `upload` on a server is stored as `application/octet-stream`;
set the content type when it matters.
