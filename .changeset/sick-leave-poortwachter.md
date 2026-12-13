---
"better-supabase": minor
---

The sick-leave block exports `poortwachterTimeline`, which computes the Dutch Gatekeeper Improvement Act deadlines (problem analysis, action plan, UWV report, first-year evaluation and the WIA application, whose week is configurable) from the dates of a person's cases, joins sickness that starts again within 4 weeks, and suspends or cancels open deadlines after recovery. `poortwachterTasks` returns a task for each upcoming deadline. No diagnosis is stored.
