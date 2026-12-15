# 1337: Validate e-invoices at the access point, with an offline rule subset

- Status: accepted
- Date: 2026-12-09
- Summary: Validate e-invoices with the access point's validator, and offline with a listed subset of the official EN 16931, BIS 3.0 and NLCIUS rules; no XSLT processor

## Context

A Peppol document must pass the official validation artefacts: the CEN/TC 434
EN 16931 rules, the OpenPeppol BIS Billing 3.0 rules, and in the Netherlands
the NPa's NLCIUS (SI-UBL 2.0) rules. They ship as Schematron compiled to XSLT
2.0. OpenPeppol publishes a set each May and November, and a set becomes
mandatory about three months later; the NPa renewed both Dutch sets with a
mandatory date of 17 August 2026. An access point refuses a document that
fails the set in force, so the app wants to know before it sends.

Running the official XSLT needs an XSLT 2.0 processor. In JavaScript that is
SaxonJS, whose npm releases (`saxon-js`, `xslt3`, last 2.7.0 in October 2024) ship under Saxonica's own licence rather than an open-source one. The
compiled artefacts are about 2 MB, change twice a year, and live on GitHub
(OpenPeppol, NPa); invariant 13 rules out vendoring a third-party rule set,
and invariant 1 rules out a runtime dependency in the core.

## Decision

Validation is an `EInvoiceValidator` port (`apiVersion: 1`) with two
implementations, and `sendEInvoice` takes one as `validator`:

- `channelValidator(channel)` is the authority: it calls the access point's
  validator (`econnectChannel` posts to `/api/v1/generic/validate`), which runs
  the artefacts its network enforces today.
- `coreRulesValidator()` runs offline, in every runtime, over the parsed UBL
  (the optional `fast-xml-parser` peer `fromUbl` already uses). It checks a
  listed subset of the rules with their official ids (`E_INVOICE_RULES`): the
  EN 16931 cardinality and calculation rules (`BR-01` to `BR-27`, `BR-CO-10`
  to `BR-CO-25`), the Peppol rules an app gets wrong (`PEPPOL-EN16931-R001`,
  `R004`, `R008`, `R010`, `R020`, `R120`, `R121`) and the Dutch rules both
  artefact sets apply to a supplier in the Netherlands (`NL-R-001` to
  `NL-R-005`, `NL-R-008`, `NL-R-009`). The fixture set in
  `tests/fixtures/e-invoicing` validates with it in CI, and each rule has a
  test that breaks it.

`allValidators` runs both. The artefact releases the rule texts follow are
pinned in `SPEC_PINS.peppolBisArtefacts` (3.0.22-hotfix) and
`SPEC_PINS.nlciusArtefacts` (2026-05) and described in `E_INVOICE_ARTEFACTS`
with the date the next set is due. Doctor rule BS740 warns from that date while
an invoices block keeps its e-invoice delivery tables, until a release pins the
newer set.

## Alternatives considered

- **Bundle SaxonJS in a Node entry and fetch the artefacts at a pinned commit
  and hash** (the splinter pattern): the only way to run the official rules
  offline, but it adds a proprietary-licensed dependency with a 2024 last
  release, a Node-only entry, a network fetch on first use, and a 2 MB
  stylesheet compiled at run time. Apps would still need the access point's
  verdict, since the network enforces its own set on its own date.
- **A pure JavaScript XSLT processor** (`xslt-processor`): XSLT 1.0 only; the
  artefacts need XSLT 2.0.
- **Access point only**: no offline check, so tests and drafts need the
  network and credentials.

## Consequences

- An app catches the common mistakes offline and gets the full official
  verdict from its access point, in one `validator` option.
- `coreRulesValidator` is not the official set; a document it accepts can
  still fail at the access point. Its docs say so.
- Each May and November a maintainer reads the release notes, bumps the pins
  and `nextDue`, and adds or changes the rules the new set touches. Revisit
  bundling when an open-source XSLT 2.0 processor runs on every runtime.
- CII and Factur-X stay out of scope; XRechnung 4.0 and ZUGFeRD 3.0 (spring 2027) and EN 16931-1:2026 come with their own pins when we follow them.
