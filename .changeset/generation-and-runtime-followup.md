---
"better-supabase": patch
---

Stage the generation manifest inside the file plan and publish multi-segment `db diff` migrations with exclusive creation and rollback so failed writes never leave partial output, track replaceable SQL outputs in `dev` watch mode for default and custom prefixes, decode `SchedulePayload` responses from `@vercel/schedules` in `vercelScheduler` while keeping raw-body compatibility, prevent post-eviction `sessionMemo` reads from reusing evicted in-flight loads, and guard `vercelRuntimeCacheAdapter` against storing durable cache fills whose tags expired while the fill ran.
