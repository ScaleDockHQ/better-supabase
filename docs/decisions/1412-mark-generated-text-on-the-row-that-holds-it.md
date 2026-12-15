# 1412: Mark generated text on the row that holds it

- Status: accepted
- Date: 2026-12-15
- Summary: `ai_origin` columns on content entries and posts, and a receipt per shown AI notice in a chat

## Context

Generated files carry a C2PA and IPTC marker. Generated text carried nothing
once an app copied it out of a chat, and no record said that a person was shown
the notice that they talk to an AI system. Article 50 of the EU AI Act has rules
on both, in force since 2 August 2026.

## Decision

One helper, `aiOriginSql`, adds four columns to a text table: the model, the
time, the reviewer and the time of the review. Content entries and posts use it.
The database sets the reviewer from the session, never from input, refuses an
agent acting for a user (ADR 1395), and drops the review when the text changes. Public reads return the two times only.
`ai_notice_receipts` keeps the first time a person was shown a version of the
notice in a chat. The docs state dates and facts, and never that an app complies.

## Alternatives considered

- One `jsonb` column. A reviewer inside JSON has no foreign key, so deleting the
  account would leave the id behind.
- A marker on sequence steps and synced mail. Steps are one JSON document with
  no row per text, and synced mail records what was sent, not who wrote it.
- An `AI-Disclosure` response header. Its Internet-Draft
  (`draft-abaris-aicdh-01`) expired in 2026 and no working group adopted it.
  `digitalSourceType` in JSON-LD is a published term.
- Refuse a run without a receipt. Some chats make it obvious that an AI answers,
  and the app knows which.

## Consequences

An app upgrades its SQL for the columns, the table and two functions. A table an
app adopted without the four columns refuses `aiOrigin` instead of dropping it.
Another block marks its text by using the helper.
