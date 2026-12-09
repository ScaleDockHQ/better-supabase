---
"better-supabase": minor
---

`time-entries` takes `selfDecideWhenTopOfChain`, the rule leave and expenses already have: `submit` approves a week at once when its owner holds `time_entries.approve` and has no active manager with a login up their reporting chain, even when other members could decide it. `selfApproveWhenTopOfChain` keeps its meaning, approving at once only when nobody else could decide the week, so apps that already set it see no change. Set `selfDecideWhenTopOfChain: true` instead to get the wider rule.
