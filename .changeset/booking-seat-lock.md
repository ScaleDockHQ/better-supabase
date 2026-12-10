---
"better-supabase": patch
---

`place_booking` now takes the seats of one resource, and of the resources it combines with, one placement at a time. Two parties racing for the last seats no longer deadlock: the second gets `BOOKING_SLOT_UNAVAILABLE`.
