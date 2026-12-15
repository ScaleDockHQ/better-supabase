---
"better-supabase": patch
---

`offboard_with_work` releases only the shift assignments in the employee's own organization. It released the person's upcoming shifts in every organization the caller could reach, so offboarding someone from one organization also took them off their shifts in another.
