# 1407: Score CVSS 4.0 from the rows of FIRST that a base vector reaches

- Status: accepted
- Date: 2026-12-15
- Summary: The advisories block carries 60 of the 270 MacroVector scores of CVSS 4.0, under their BSD-2 licence

## Context

CVSS 4.0 has no formula. A score comes from a table of 270 MacroVector scores
that experts ranked, corrected by the distance to the vector's highest severity.
The block validated 4.0 vectors and left the score empty, so a vulnerability
with only a 4.0 vector had no severity. FIRST publishes the table in its
reference calculator under the BSD-2-Clause licence.

## Decision

`src/blocks/advisories/cvss4-lookup.ts` carries the 60 rows a vector of base
metrics reaches or compares with. `cvss4.ts` implements section 8 of the
specification on top of it. The licence is in `THIRD_PARTY_NOTICES.md`, which
ships in the package. `tests/standards/cvss.test.ts` checks the scores against
the examples FIRST publishes.

`parseCvss` scores base metrics only, as it does for 3.x. A vulnerability keeps
one vector, and enrichment prefers a 3.x one, because CSAF 2.0 has no field for
a 4.0 score.

## Alternatives considered

- All 270 rows. 210 of them need a threat or an environmental metric, which the
  block does not store.
- A dependency. The published packages score more than base vectors need, and
  blocks add no dependencies.

## Consequences

Threat and environmental scoring would need the other rows. Moving CSAF to 2.1
would let an advisory carry the 4.0 score.
