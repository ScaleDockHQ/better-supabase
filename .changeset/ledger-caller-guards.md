---
"better-supabase": patch
---

The ledger's `place_ledger_hold` and `release_ledger_hold` now refuse a read-only session (`ACTOR_READ_ONLY`), as posting, reversing and capturing do, and `list_ledger_accounts` without a tenant reads only the organizations the caller is a member of instead of every organization's accounts.
