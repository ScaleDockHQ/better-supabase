# 1350: CODA import and a file delivery port in banking

- Status: accepted
- Date: 2026-12-10
- Summary: CODA import maps into the statement types with the OGM as the match reference, and a file delivery port feeds `syncDelivery`

## Context

Belgian banks deliver statements as CODA files, and small firms mostly get them
through an accountant tool such as CCH Codabox. The banking block read CAMT.053
and MT940 and had a feed provider port, but no CODA reader and no port for a
service that delivers files (report item BS-I13).

## Decision

`parseCoda` in `src/blocks/banking/coda.ts` reads CODA version 2 into
`ParsedBankStatement` with the new format `coda`, which joins `camt053`,
`mt940`, `csv` and `feed` in the statement format check. A structured
communication of type 101 becomes the OGM `+++123/4567/89012+++` in
`structuredReference`, which the existing suggestion code compares with the
invoice number. The movement's `externalId` is its entry date, statement number
and movement number. `BankFileDelivery` in `delivery.ts` is a pull port
(`files`, optional `acknowledge`), `parseBankStatementFile` picks the parser
from the content, and `Banking.syncDelivery` imports each statement through
`importStatement`, so the existing `externalId` check is the dedupe. `coda` is
added to `SPEC_PINS`.

## Alternatives considered

- Convert CODA to CAMT.053 text first: it loses the structured communication
  type and adds a second parse.
- A webhook delivery port: a webhook is a route the app owns, which can call
  `parseBankStatementFile` and `importStatement`, so the library ships the pull
  side only.

## Consequences

Belgian tenants import CODA by file or through a delivery service with no new
dependency. Records 3 (information) and 4 (free message) are skipped, so a
bank that puts the counterparty only there shows an empty one. A bank
statement format check in an existing database changes with the next generated
migration.
