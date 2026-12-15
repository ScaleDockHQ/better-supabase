# 1356: Rank route stops by the time left on their SLA

- Status: accepted
- Date: 2026-12-10
- Summary: Route stops can be ranked by the time left on their SLA through a wrapper around any route optimizer

## Context

`dispatch` orders a technician's day with a `RouteOptimizer` and re-plans it on
work order events. The optimizer sees places, windows and travel, not SLAs, so a
job about to breach its SLA can sit last on a short route. IFS ranks urgency
by an SLA curve in a separate optimization product that bsb should not rebuild,
and BS-I18 asks for a small ordering option on the port that exists.

## Decision

- `slaWeightedOptimizer(optimizer, { deadlineOf, now, urgentWithinMinutes })`
  wraps any `RouteOptimizer`. A stop with `urgentWithinMinutes` (default 240) or
  fewer minutes left, or past its deadline, goes first, least time left first.
  The wrapped optimizer orders the other stops from the last urgent one and
  keeps its own travel legs; the urgent stops get straight-line estimates. With
  no urgent stop the wrapped optimizer answers alone.
- `optimizeRoute` and `replanRoute` take `sla: { deadline, urgentWithinMinutes?,
  now? }`, which wraps the optimizer for that call. The route's `optimizer`
  then reads `sla-weighted(<name>)`.
- The block takes the deadline from the caller and does not read the `sla`
  block, so any SLA source works.
- Technician skills and certifications are not a route constraint. They decide
  who may take a job, which is a booking-time choice and belongs to the
  assignment step (BS-I7), not to the order of stops.

## Alternatives considered

- A hard time window from the SLA deadline. It makes the optimizer drop stops
  it cannot meet instead of ranking them, and the windows are the caller's.
- A weighted cost inside the optimizer port. It changes a versioned port
  (`apiVersion: 1`) for one ordering rule.

## Consequences

SLA-driven ordering works with nearest neighbour, OpenRouteService or any
other optimizer, with no change to the port. Urgent stops lose their optimized
legs, which is the price of putting them first.
