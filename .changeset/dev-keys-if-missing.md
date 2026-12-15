---
"better-supabase": minor
---

`better-supabase dev keys --if-missing` creates the signing key file only when it is absent and exits 0 without a change when it exists, so a setup script can run it on every start.
