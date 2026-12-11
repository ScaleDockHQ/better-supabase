---
"better-supabase": minor
---

`optimizeRoute` and `replanRoute` in `dispatch` take an `sla` option that drives the stops closest to breaching their SLA first, and `slaWeightedOptimizer` wraps any `RouteOptimizer` the same way. Without an urgent stop the optimizer's own order stands.
