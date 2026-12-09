---
"better-supabase": patch
---

`time-entries.options.selfApproveWhenTopOfChain` now also approves a week at once when its owner holds `time_entries.approve` and has no active manager with a login up their reporting chain, even when other members could decide it, the same rule `selfDecideWhenTopOfChain` applies to leave and expenses. Before, the week went to another approver unless nobody else could decide it.
