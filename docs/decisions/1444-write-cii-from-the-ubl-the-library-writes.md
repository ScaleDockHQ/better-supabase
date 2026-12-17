# 1444: Write CII from the UBL the library writes

- Status: accepted
- Date: 2026-12-16
- Summary: `toCii` binds the terms of `toUbl` to CII, and `embedFacturX` takes the PDF library as a port

## Context

[ADR 1425](1425-write-xrechnung-as-a-profile-of-the-ubl-writer.md) left CII out,
because nobody needed it. German and French companies that don't use Peppol send
a Factur-X or ZUGFeRD PDF, which holds the invoice as CII, and a purchase
department receives them. EN 16931 has one set of terms and two syntaxes.

## Decision

`toCii` calls `toUbl` with the new profile `en-16931`, which is the European core
without the Peppol additions, and writes each element of that document as its CII
counterpart. `fromCii` does the reverse and ends in the reader `fromUbl` uses. So
the totals, the VAT breakdown, the refusals and the rounding exist once.

`embedFacturX` takes a `FacturXWriter`, a versioned port over the app's PDF
library, and gives it the file, its relationship and the XMP metadata. The writer
and the renderer answer for PDF/A-3. The library checks that a PDF goes in and
comes out, and the docs say that this is all it checks.

This replaces the point about CII in ADR 1425. The rest of it stands.

## Alternatives considered

- A second writer from the invoice to CII. It would repeat every total and VAT
  rule of `toUbl`, and the two would drift.
- A neutral model that both writers read. It is the cleaner shape, and a larger
  change to `toUbl` than this feature is worth.
- Depend on `pdf-lib` as an optional peer. It can't make a PDF into PDF/A, so the
  app would need more than one library anyway.
- Write MINIMUM and BASIC WL. They are no full invoices and lack the lines a
  purchase bill needs.

## Consequences

`toCii` is async and needs `fast-xml-parser`, as the readers do. A term added to
`toUbl` has to be added to `cii.ts` too, or it is lost; the test that compares
both readers covers the terms a bill has. Factur-X 1.10 applies from 4 January 2027.
