---
"better-supabase": minor
---

**Breaking:** the blocks on the sales, purchasing and staff flows declare the status columns of their tables as state machines. A trigger refuses a move the machine doesn't have with `STATE_TRANSITION_INVALID`, whoever asks, and a move only a person may make (sign a quote, void or write off an invoice, place a purchase order, hire an applicant) now refuses an agent by every route, a direct update of the column included. A job of yours that updates the status of a block's table outside its functions has to follow a declared move, run as an import, or name a machine of its own in `blocks.state-machine.options.machines`. `revert_audit_entries` fails on a status change that no declared move undoes, such as an issued invoice back to a draft.

Each move records `<record>.status_changed` with `from`, `to` and `transition`, the name of the move, and gets a history row when `state-machine` is installed. An automation can run on one move: `trigger: "invoice.status_changed:write_off"`. A machine of your own on a block's table still gives one event per change: named after the block's record, the block records it, with the subject `quotes/<id>` where it was `statuses/quote/<id>`; under another name, your machine records it and the block doesn't. The docs page of `state-machine` lists every record and its moves. Run `better-supabase upgrade`.
