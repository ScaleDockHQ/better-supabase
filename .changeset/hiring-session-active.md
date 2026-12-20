---
"better-supabase": patch
---

With the `sessions` block installed, the hiring block's security definer functions (`upsert_job`, `apply_to_job`, `close_application`, `submit_scorecard`, `schedule_interview` and the screening and retention functions) refuse a token whose session was signed out, revoked or banned (`ACTOR_SESSION_ENDED`), as the `bsb_session_active` policies already do for direct table access.
