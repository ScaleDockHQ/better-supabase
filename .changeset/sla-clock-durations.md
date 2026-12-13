---
"better-supabase": minor
---

SLA clocks report both durations: `elapsedSeconds` is the actual time from the start, pauses included, `pausedSeconds` the time paused, and `activeSeconds` the adjusted time without the pauses. A clock that is met while paused now adds that last pause to its stored paused time.
