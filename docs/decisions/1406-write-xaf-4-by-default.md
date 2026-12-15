# 1406: Write XAF 4.0 by default and follow its schema

- Status: accepted
- Date: 2026-12-15
- Summary: `xafAdapter()` writes XAF 4.0, the only audit file the Dutch tax authority takes from 2027

## Context

The Dutch tax authority announced on 22 April 2026 that it takes only
XAF 4.0 from 1 January 2027, also for the books of earlier years. The adapter
wrote 3.2. Release pack 4.0.3 holds the schema, a test file and explanatory
notes, and the notes print another target namespace than the schema and the test
file do.

## Decision

`xafAdapter()` writes 4.0 unless `version: "3.2"` is passed, and reads both. The
element names, their order and the namespace come from the schema in the release
pack, which is vendored with its test file in `tests/standards/schemas`. Where
the notes differ, the code follows the schema, because a file is validated
against it. RGS codes are written only when the ledger has them, since the
authority asks for them only from software that already does.

## Alternatives considered

- Keep 3.2 as the default for one release. A file written in January would be
  refused with no warning from the library.
- Drop 3.2. Files from earlier years still have to be read, and 3.2 is accepted
  until the end of 2026.

## Consequences

A 4.0 export throws without the company's country and tax id. 3.2 writing can
go in a release after 2026; reading it stays.
