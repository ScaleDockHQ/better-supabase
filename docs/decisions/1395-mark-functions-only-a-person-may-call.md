# 1395: Mark the functions only a person may call

- Status: accepted
- Date: 2026-12-15

## Context

An approval is a human decision, so the generator puts an actor check at the
start of every function named `decide_*`, `approve_*`, `reject_*`, `sign_off_*`
or `countersign_*`. The check refuses an OAuth client, an agent acting for a
user and a support or impersonation session with `ACTOR_APPROVAL_FORBIDDEN`.

The name was the only signal. A function that signs, confirms, reviews, pays,
posts or refunds under another name had no check, so an agent that held the
user's permission could sign a contract, confirm an order or post a payment
batch in that user's name. The permission check can't stop it, because the
user holds the permission.

## Decision

A module writes the line `-- @bsb-human-only` directly above the
`create or replace function` of such a function. `guardApprovals`
(`src/sql/actor-guard.ts`) puts the same check in every marked function, as its
first statement. A marked function needs a plpgsql body, and the generator
throws when it has none. The prefixes keep working without a marker.

A function that is a decision for one value only checks inside that branch:
`record_consent` refuses for `granted` (withdrawing stays open),
`transition_contract` for `activate`, and `run_subscription_billing` for a run
that is not pro forma.

The service role passes the check, as before: a server job, a webhook handler
and an import have no actor. A person with a normal session passes too.

`tests/sql/actor-write-guard.test.ts` reads every function a signed-in user may
call, from all modules. It fails when a function has a decision name, writes a
column that records who decided, or books money, and has neither the check nor
an entry in `OPEN_TO_AGENTS`. Each entry must be named in the list below.

### Functions that stay open to agents

- **The answer is about the caller's own agenda or membership, and the caller
  can take it back.** `accept_guest_invite`, `accept_invitation`,
  `accept_invitation_by_id`, `decline_invitation`, `decline_invitation_by_id`,
  `accept_task`, `decline_task`, `decline_rfq_supplier`,
  `respond_calendar_event`.
- **"Confirm" means an upload ended.** `confirm_ai_file`, `confirm_attachment`.
- **An appointment or a rental that a cancellation undoes.** `confirm_booking`,
  `confirm_booking_pencil`, `check_out_rental`, `cancel_rental`.
- **It records money that already moved, or a return filed elsewhere.** The
  decision was made at the bank, the provider or the tax office.
  `allocate_payment`, `unallocate_payment`, `apply_bank_rules`,
  `apply_party_credit`, `release_invoice_overpayment`, `open_payment`,
  `record_financing_payment`,
  `record_funding_claim_response`, `record_gift_payment`,
  `record_invoice_payment`, `record_party_payment`, `record_rent_payment`,
  `record_rental_payment`, `record_vat_filing`, `reverse_invoice_payment`,
  `reverse_payment_mandate_collection`, `set_subscription_payment`,
  `settle_booking_charge`, `sync_payment`, `sync_payment_refund`.
- **A business event that books as a side effect.** An app that wants a person
  here adds an approval policy. `close_till_session`, `deposit_till_cash`,
  `complete_production_order`, `create_invoice_charge`, `issue_invoice`.
- **It only reserves an amount.** `place_ledger_hold`. Capturing the hold is
  marked.
- **It corrects a record and moves no money.** `dismiss_duplicate`,
  `merge_duplicates`, `reverse_time_rule_run`, `void_charges`,
  `void_donation_receipt`.
- **It writes text.** `file_appeal`, `post_incident_update`, `reply_to_review`,
  `delete_review`.
- **It calls a function that has the check.** `pay_payment_batch` calls
  `post_payment_batch`, which refuses.

The test does not flag these, and they stay open for the reasons given:
closing, locking and reopening an accounting period (reopening undoes it),
`consume_approval` (it uses a decision a person made), the functions that write
a draft which a person or `issue_invoice` takes further (`credit_invoice`,
`contract_from_quote`, `invoice_from_order`, `invoice_from_contract`,
`invoice_from_purchase_order` and `invoice_from_work_order`) and the moderation
functions (an app uses an agent for a first pass, and every action has a
reversal and an appeal).

## Alternatives considered

- **More name prefixes.** `post_*` would cover `post_incident_update`, and
  `confirm_*` would cover `confirm_attachment`. The name doesn't say whether the
  call is a decision.
- **A list of names in the post-pass.** It sits far from the function, and a
  rename drops the check without an error.
- **A scope or a permission key.** The user holds the permission, and a tool can
  ask for the scope. `interactiveOnly` remains the way for an app to keep a
  whole permission key from agents.
- **Block every function that books money.** Recording a payment that arrived
  is the work people give to an agent first.

## Consequences

An agent or OAuth client that called a marked function now gets
`ACTOR_APPROVAL_FORBIDDEN`. The app has to ask the person to do the step, or
run it on the server with the service role after an approval. A support session
can no longer sign, pay or post for the customer either.

A new function of this kind can't merge without a choice: the marker, or an
entry in the list above with its reason.
