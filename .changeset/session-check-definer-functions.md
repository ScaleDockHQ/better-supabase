---
"better-supabase": patch
---

With the `sessions` block and its `policies` option on, the `tags`, `webhooks` and `invitations` functions a user calls now refuse an access token whose session was signed out, revoked or banned, with SQLSTATE `28000` and the hint `SESSION_REVOKED`. These `security definer` functions skipped the restrictive session policies, so a stolen token kept working in them until it expired.
