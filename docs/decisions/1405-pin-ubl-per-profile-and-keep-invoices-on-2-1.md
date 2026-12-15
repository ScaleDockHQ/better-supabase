# 1405: Pin UBL per profile and keep invoices on 2.1

- Status: accepted
- Date: 2026-12-15
- Summary: `SPEC_PINS.ublEn16931` stays 2.1 for invoices; `SPEC_PINS.ubl` is the newest release the reader takes

## Context

One pin, `SPEC_PINS.ubl`, stood for everything UBL. UBL 2.5 became an OASIS
Standard on 12 August 2026. EN 16931 reaches UBL through its syntax binding,
CEN/TS 16931-3-2, which binds UBL 2.1, and Peppol BIS Billing 3.0 and NLCIUS
follow it. An invoice on a newer release would fail at the access point.

## Decision

`SPEC_PINS.ublEn16931` is 2.1 and is what `toUbl()` writes. `SPEC_PINS.ubl` is
2.5: what `fromUbl()` reads, and what a writer for a document type outside
EN 16931 would use. `SPEC_PINS.nlcius` names the NLCIUS release apart from its
validation artefacts. The customization and profile identifiers live once, in
`src/e-invoicing/profiles.ts`, for the writer and the validator.

UBL 2 releases only add optional content, so `fromUbl()` needs no version
switch. It also reads the collection lines 2.5 adds.

## Alternatives considered

- Move the one pin to 2.5. The pin would claim a version no invoice may use.
- Keep the one pin at 2.1. Order, catalogue and despatch documents, which have
  no EN 16931 binding, would start on an old release.

## Consequences

Code that read `SPEC_PINS.ubl` as the version of an invoice reads
`SPEC_PINS.ublEn16931`. The invoice pin moves only when CEN publishes a binding
to a newer UBL. There is no writer on 2.5 yet.
