---
"better-supabase": minor
---

`dispatch` plans routes with time windows and keeps the plan. `RouteOptimizer` (still `apiVersion: 1`) takes an optional `window` per stop and `departAt` per request and may answer `legs`, the travel into each stop; `optimizeStops` fills in straight-line legs and returns the clock along the order. `nearestNeighbourOptimizer` now respects windows. New `openRouteServiceOptimizer` (OpenRouteService's optimization endpoint over `fetch`, no dependency). The database stores `travel_seconds`, `travel_meters` and `arrive_at` on `dispatch_route_stops`, and `source`, `optimizer` and `optimized_at` on `dispatch_routes`; `technician_day` returns them. Run `better-supabase upgrade` to add the columns and the new `optimize_dispatch_route` function.

A manual order wins: `planRoute` marks the route `manual`, and the new `dispatch.replanRoute` and `dispatchReplanner` leave a manual or unplanned day alone. `dispatchReplanner` re-plans a technician's day from the block events `work_order.scheduled`, `work_order.unscheduled` and `work_order.status_changed` to `cancelled`, after commit and never inside a user transaction. `optimizeRoute` is the explicit re-run; it now keeps started stops first, skips cancelled ones, and stores the travel. `dispatch_route.planned` carries `source`, and `work_order.unscheduled` and `work_order.status_changed` carry `startsAt`.
