---
"better-supabase": minor
---

**Breaking:** a state machine names its events after its record, so a consumer, a webhook or an automation can ask for the changes of one kind of record. Run `better-supabase upgrade` for `state-machine`, which renames the events in stored automations, webhook endpoints and outbox consumers, and the stored events that are not delivered yet. Then rename them in your code:

| Old              | New                       | Example                |
| ---------------- | ------------------------- | ---------------------- |
| `status.changed` | `<record>.status_changed` | `deal.status_changed`  |
| `status.paused`  | `<record>.status_paused`  | `quote.status_paused`  |
| `status.resumed` | `<record>.status_resumed` | `quote.status_resumed` |
| `status.flagged` | `<record>.status_flagged` | `quote.status_flagged` |

`<record>` is the machine's name. To handle every machine, use `*.status_changed`, which `outbox.register`, `activitySink`, `watcherSink`, `forwardBlockEvents` and `startOnEvent` now accept. Save stored workflow definitions with a `status.changed` trigger again with the new name. Types come from the generated `machineEvents`, as a further argument of `defineBlocks`, instead of from the block. A machine on a record whose own block already records `<record>.status_changed`, such as `work_order`, records none, so each change is one event. The data gains `id`, the record's id.
