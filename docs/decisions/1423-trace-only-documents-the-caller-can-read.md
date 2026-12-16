# 1423: Trace only documents the caller can read

- Status: accepted
- Date: 2026-12-16

## Context

A trace crosses blocks. The member who handles payments may read invoices and no
quotes, and a link row holds the types and ids of both documents. A trace that
returned every link would tell that member which deal and quote lie behind an
invoice, and a bad link could lead into another organization.

## Decision

`trace_document` runs as the caller. It answers `DOCUMENT_LINKS_NOT_FOUND` for a
start document the caller can't read, the same as for a missing one. For every next
document it asks `document_readable`, which looks up the row in the trace's
organization under the table's own row level security. The walk stops at a document that
isn't readable, does not continue behind it and doesn't report that it stopped.
`truncated` is set only for documents the caller can read.

A type that no block owns and `config.recordTypes` does not name is never returned,
because nothing says who may read it.

The read policy of the link table asks for `document_links.read` and for the read
permission of both types. It is a check per type, so it stays an index condition.

## Alternatives considered

- **Show a placeholder for a hidden document.** It says that there is a quote, which is
  what the permission hides.
- **Continue behind a hidden document.** The deal behind a hidden quote would appear
  without the step that explains it, and its presence reveals the quote.
- **Check each row in the link table's policy.** A list of links would look up two
  documents per row, in as many tables as there are types.

## Consequences

Two members can get different traces of one payment. Where row scopes hide single rows
of a type, a caller with that type's permission can still see the id in a link row, so
a screen should show `trace`. `supabase/tests/database/document_flow.test.sql` tests
the permission, the other organization, a link that crosses organizations and the
anonymous caller.
