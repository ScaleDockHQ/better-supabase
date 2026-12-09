---
"better-supabase": patch
---

Doctor BS310 reports a second audit or `updated_at` trigger only when it fires for the same event on the same row as the module's, so one audit trigger per event is no longer reported as a duplicate.
