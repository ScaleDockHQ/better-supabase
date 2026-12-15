# 1410: Write XRechnung as a profile of the UBL writer

- Status: accepted
- Date: 2026-12-15
- Summary: `toUbl` takes `profile: "xrechnung-3.0"`; one writer, two specification identifiers

## Context

German public buyers take XRechnung, and German companies must be able to send
structured invoices in the coming years. XRechnung 3.0 is a CIUS of EN 16931
like Peppol BIS Billing 3.0: the same UBL 2.1 document, another specification
identifier, and more mandatory terms. KoSIT publishes the rules as a Schematron
and a validator under Apache-2.0.

## Decision

`toUbl` takes a `profile`, `peppol-bis-3` by default. The XRechnung profile
changes the specification identifier, writes a 0 rate for a breakdown that is
not subject to VAT (BR-DE-14), ends a cash discount line with a line break
(BR-DE-18), and throws one `TypeError` that names every missing term.
`xrechnungValidator` is the core rule engine with the `BR-DE` rules and the
Peppol rules KoSIT copies. `E_INVOICE_ARTEFACTS.xrechnung` pins the artefact
set, so doctor reports when a newer one is due (BS740).

## Alternatives considered

- A `toXrechnung` function. It would repeat every option and every total check
  of `toUbl`.
- Run the official Schematron. It needs an XSLT 2 processor, which is a Java or
  a large WebAssembly dependency for every app.
- Write CII too. XRechnung accepts UBL, and no request needs CII or the
  ZUGFeRD PDF.
- Drop the six decimal limit by rounding amounts. The rules compare amounts, so
  they keep ten decimals and cut off the rest.

## Consequences

The Peppol output keeps its bytes, which a digest in the tests asserts. Each
XRechnung version gets its own profile value, because a buyer names the version
it takes. KoSIT's validator stays the reference: rerun it on the writer's output
when the pin moves.
