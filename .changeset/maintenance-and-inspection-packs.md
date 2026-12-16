---
"better-supabase": minor
---

Offline packs can hold maintenance plans, meters, readings and calibrations, and inspections with their findings. The compiler now states a team check such as `inspection_role(id) is not null`, so an inspection syncs to its team members without `inspections.read`. A meter reading sent again with the same value and `readAt` counts once.
