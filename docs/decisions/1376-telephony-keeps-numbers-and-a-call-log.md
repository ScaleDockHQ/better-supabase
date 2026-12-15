# 1376: Telephony keeps numbers and a call log behind a provider port

- Status: accepted
- Date: 2026-12-11
- Summary: Telephony keeps phone numbers and a call log behind a provider port, with recording governed by the number and the call's consent

## Context

BS-N17 asks for telephony and a call log behind a provider port, with calls
linked to contacts and records. The report's VoIP integration in Odoo is a
softphone and provider modules. The library has no telephony and must not depend
on a provider SDK. `activities` already has a `call` kind, but a logged activity
is a person's note, not a record the provider writes from a webhook with a
duration, a recording and a transcript.

## Decision

- A `telephony` block, category `crm`, with `phone_numbers` and `calls`.
- A `TelephonyProvider` port, passed to `createTelephony`, with
  `parseWebhook(request)` that verifies and parses the provider's request and an
  optional `dial`. The block never imports a provider. The port is not in
  `BlockPorts`, which holds ports other blocks supply.
- One write path, `call_upsert`, behind `record_call` (service role, from a
  webhook) and `log_call` (a user with `telephony.write`). It is idempotent on
  `(tenant, provider, provider_call_id)`, so a webhook that arrives twice, or a
  call that moves from ringing to completed, is one row. A number belongs to one
  organization (`e164` is unique), so a webhook can name no organization and the
  call's own number finds it.
- Linking: the `parties` option maps a subject type to its phone columns, and
  the other party's number is compared with them as digits in the same SQL that
  writes the call. A call may name its record, and `update_call` links or
  unlinks one later.
- Recording is a policy the database enforces. A number's `recording_mode` is
  `off`, `consent` or `always`; with `off` the recording path is dropped, with
  `consent` it is kept only when the call's `recording_consent` is true. The
  column holds a storage path, never a URL.
- Call events carry `subjectType` and `subjectId`, so the `activities` timeline
  sink puts `call.completed` and `call.missed` on the record. The block does not
  write activity rows itself.

## Alternatives considered

Writing calls as `activities` rows would lose the provider id, the status
machine, the recording and the idempotency. A provider-specific webhook per
vendor would make the library own signature schemes that change. Storing the
recording URL is easy and leaks a signed link into backups.

## Consequences

The number comparison does not guess a country code, so numbers must be stored
in E.164 form. A call with two matching records links to the first by id. Call
transcripts and summaries are plain text the app writes; the block runs no
speech to text.
