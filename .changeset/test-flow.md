---
"better-supabase": minor
---

`testFlow` in `better-supabase/testing` runs a business flow through your blocks in one transaction that rolls back. Named users act under their own row level security, `drain` runs the organization's automations on the events they caused, and `expectTrace` and `expectEvents` check the documents and events that came out.
