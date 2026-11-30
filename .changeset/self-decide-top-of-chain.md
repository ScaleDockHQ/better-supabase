---
"better-supabase": minor
---

With `selfDecideWhenTopOfChain`, the expenses and leave blocks now let a requester who holds the approve permission and has no active manager up their reporting chain decide their own expense or leave request, even while other approvers can decide it too. The earlier rule, where the owner decides only when nobody else can, still applies, and a claim filed for someone else stays with the other approvers. The audit summary of a self-decided expense now reads "approved an expense as its owner or creator (self-decided)".
