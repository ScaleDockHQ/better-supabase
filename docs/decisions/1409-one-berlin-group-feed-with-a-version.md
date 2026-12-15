# 1409: Read both Berlin Group lines through one feed

- Status: accepted
- Date: 2026-12-15
- Summary: `berlinGroupFeed` takes `version: "2"` for the PSD2 Compliance V2 Suite and keeps 1.3.x as the default

## Context

The Berlin Group moved NextGenPSD2 1.3.x to its archive. The XS2A interface is
now part of the openFinance API Framework as the PSD2 Compliance V2 Suite
(Implementation Guidelines 2.4.2 and Data Dictionary 2.4.1 of 31 July 2026, both
public). Many banks still serve 1.3.x. The calls, headers, paging and amounts
the feed uses are the same in both. Four fields of a transaction moved: the party
names, the remittance text, the creditor reference and the end-to-end id.

## Decision

`berlinGroupFeed` takes `version`, `"1.3"` by default or `"2"`. Each version has
its own function for those four fields, so one never reads the fields of the
other. `SPEC_PINS.berlinGroupXs2a` stays 1.3.12, and
`SPEC_PINS.berlinGroupXs2aV2` pins the V2 suite.

## Alternatives considered

- A second feed function. It would copy the paging, the host check and the error
  mapping for a difference of four fields.
- Read the version from the base URL. A bank chooses its own path, so a wrong
  guess would silently drop the names and the remittance text.

## Consequences

A bank's move to V2 is a config change in the app. The feed is tested with the
examples of the guidelines, not against a bank. Consents, payment initiation and
signing stay outside the adapter for both versions.
