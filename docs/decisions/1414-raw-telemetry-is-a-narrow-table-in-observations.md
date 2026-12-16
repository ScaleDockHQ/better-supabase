# 1414: Raw telemetry is a narrow table in observations

- Status: accepted
- Date: 2026-12-16
- Summary: options.telemetry adds partitioned points, the latest value and batch keys to the observations block, without definitions, events or audit rows

## Context

`createTelemetryHandler` turns a batch into meter readings and forgets the
other points. An observation is the closest table the library has, but each one
checks a record and a definition, gets a flag, records an event and an audit
row, and is indexed five times. A device that reports every ten seconds makes
about three million points a year per metric.

## Decision

Telemetry is an option of `observations`, not a block of its own: both store
values over time, and the same people read them. It has its own tables.
`telemetry_points` has the key (tenant, device, metric, observed_at), so the
primary key removes duplicates and serves the series. It is partitioned by
month of `observed_at`, which allows that key and lets retention drop a whole
month. A BRIN index on `observed_at` serves a range over all devices.

A batch key is stored with a hash of its points and the counts it answered.
The key makes a retry cheap and exact. The points' own key still holds after
the batch key is gone.

`telemetry_latest` is a table, because the newest row per device and metric
over many partitions is the read every dashboard makes. Only a newer point
changes it.

The retention is the option's `keepFor`, or a data-lifecycle policy on the kind
`telemetry`. It has no link to audit retention.

## Alternatives considered

Using `observations` with `partitioned: true` keeps one table, but its
partition key is `created_at`, so it can't enforce a unique reading, and every
point would still be audited. A time-series extension is not available on every
Supabase project.

## Consequences

- A device is a plain id and not a record, so row scopes and record access do
  not apply to telemetry.
- A point that arrives again with another value keeps the first value.
- The tables can't be mapped to an app's own.
