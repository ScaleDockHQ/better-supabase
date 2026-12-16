---
"better-supabase": minor
---

Qualifications can be checked again when work is completed or signed off.

- `maintenance.options.requalifyOnCompletion` refuses to complete a work order whose technician no longer holds the qualifications its plan requires, or a task the completing person isn't qualified for.
- `signatures.options.qualifications` adds `requireQualifications` to a signature request, and signing fails with `SIGNATURE_UNQUALIFIED` for a signer who doesn't hold them that day.

Both are off by default. A maintenance plan with `workItems: "tasks"` now also moves on when its task closes through a state change: before, only an update that set `closed_at` itself reached the plan.
