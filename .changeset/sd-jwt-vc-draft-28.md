---
"better-supabase": minor
---

`verifySdJwt({ vct })` and OpenID4VP requests accept a credential that lists the type in `aka_vcts`, as SD-JWT VC draft-28 defines it, and a presentation that selectively discloses `iss`, `exp`, `cnf`, `vct`, `aka_vcts`, `status` or another claim the draft forbids is refused. The Token Status List pin moves to draft-22.
