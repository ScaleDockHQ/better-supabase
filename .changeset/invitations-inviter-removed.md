---
"better-supabase": patch
---

Invitations: deleting the inviter's account now revokes their open invitations (or expires them when `revokedAt` is mapped to `null`). The foreign key set `invited_by` to null, and accepting re-checks only a named inviter's authority, so such an invitation was accepted without that check.
