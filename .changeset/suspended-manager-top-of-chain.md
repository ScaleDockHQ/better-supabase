---
"better-supabase": patch
---

The top of chain rule of `leave` and `expenses` (`selfDecideWhenTopOfChain`) and `time-entries` (`selfApproveWhenTopOfChain`) no longer counts a manager whose membership of the organization is missing or suspended (`disabled_at` set), since such a manager cannot decide. Before, a suspended manager kept the requester from deciding their own request while nobody up the chain could.
