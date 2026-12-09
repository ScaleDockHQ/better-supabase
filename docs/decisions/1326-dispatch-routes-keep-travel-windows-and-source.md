# 1326: Dispatch routes keep travel, time windows and who ordered them

- Status: accepted
- Date: 2026-12-09
- Amends: [0158](0158-route-optimizer.md)

## Context

ADR 0158 put route ordering behind a versioned `RouteOptimizer` port and left
two things out: time windows per stop, and keeping what the optimizer worked
out. A route stored only the order of work orders, so a dispatcher saw no travel
time, and nothing told an automatic re-plan from a hand-ordered day. Field
service planners (Odoo, Jobber) show ordered versus optimized routes with travel
time and re-plan when a job is added or cancelled.

## Decision

- The port stays `apiVersion: 1` and grows only optional fields: a stop takes
  `window` (`opensAt`, `closesAt`), a request takes `departAt` and
  `averageSpeedKmh`, and an answer may carry `legs`, the travel into each stop
  (`distanceMeters`, `durationSeconds`). `optimizeStops` fills in what an
  optimizer leaves out (straight-line legs, totals) and returns the clock along
  the order (`schedule`, with a `late` flag per stop).
- `nearestNeighbourOptimizer` respects windows: up to eight stops it tries every
  order for the fewest late stops, then the shortest travel; beyond that it
  drives to the stop that can start soonest. Without windows it is unchanged.
- `openRouteServiceOptimizer` is the one bundled adapter for a service with a
  public HTTP API: OpenRouteService's optimization endpoint (VROOM) over
  `fetch`, with no dependency. A failure, or stops left unassigned, falls back to
  nearest neighbour through `optimizeStops`.
- `dispatch_route_stops` stores `travel_seconds`, `travel_meters` and
  `arrive_at` per stop; `dispatch_routes` stores `source` (`manual` or
  `optimizer`), `optimizer` and `optimized_at`. `plan_dispatch_route` (a person
  ordering stops) sets `source = 'manual'` and clears the travel. A new
  `optimize_dispatch_route` saves an optimizer's plan.
- Manual wins: `optimize_dispatch_route(..., replan => true)` locks the route
  and does nothing when it is `manual` or missing. `dispatch.optimizeRoute` is
  the explicit re-run and always plans; `dispatch.replanRoute` is the guarded
  one.
- `dispatchReplanner` listens to `work_order.scheduled`, `.unscheduled` and
  `.status_changed` to `cancelled`, and calls `replanRoute` for that technician
  and day, one at a time per day. It runs from the block event after commit,
  never inside the user's transaction. `work_order.unscheduled` and
  `.status_changed` carry `startsAt` so the handler knows the day.
- Started stops (not `scheduled`) keep their place at the front; the rest are
  ordered from the last of them.

## Alternatives considered

- Re-plan in a database trigger. A routing call is a network call and cannot
  run in a transaction (ADR 0158).
- A new `apiVersion: 2`. Every change is optional, so a version 1 optimizer
  keeps working.
- Store coordinates on work orders. Geocoding stays the app's concern (`locate`).
- Re-plan every day with a changed job, planned or not. A day nobody planned by
  optimizer is left to its dispatcher.

## Consequences

- A dispatcher sees travel time per stop and the planned arrival, and a manual
  reorder is never overwritten by an automatic re-plan.
- A job moved from one technician to another re-plans the new technician's day;
  the old technician's route is not re-planned (the event does not name it).
- `optimize_dispatch_route` is `security definer` like `plan_dispatch_route`, because the route tables have no write policies; `practices-baseline.json` raises `dispatch` from 84 to 90 (one function in six golden variants).
- The end leg of a route (back to the depot) is in `optimization.legs` but not
  stored.
- ORS needs a start or an end location; time windows go to the service as
  seconds from the departure.
