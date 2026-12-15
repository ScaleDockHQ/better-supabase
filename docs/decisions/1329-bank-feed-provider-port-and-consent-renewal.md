# 1329: A bank feed provider port with linked accounts and consent renewal

- Status: accepted
- Date: 2026-12-09
- Summary: A versioned bank feed provider port links accounts, renews consents and pages transactions; the dedupe also spans files and feeds

## Context

`BankFeed` (ADR 0153) reads transactions over a consent the app made
elsewhere. It cannot link an account, renew a consent or resume a feed, and a
feed page that overlaps a CAMT.053 file added duplicates, because a file
entry's `externalId` (the bank's entry reference) differs from an
aggregator's transaction id.

## Decision

- **A second, versioned port.** `BankFeedProvider` (`apiVersion: 1`) has
  `startLink`, `finishLink`, `renewConsent` and a cursor-paged `transactions`.
  `BankFeed` stays for banks with a consent in hand. `Banking` drives the
  provider: `startLink`, `finishLink`, `renewConsent`, `syncConnection`,
  `notifyExpiringConsents`, `connection` and `disconnect`.
- **One Ponto adapter.** `pontoProvider` runs OAuth 2 with PKCE and reads
  `/accounts` and `/accounts/{id}/transactions`. Its client secret and each
  holder's refresh token live in a `CredentialProvider`; the adapter stores a
  rotated refresh token before using the access token and serializes refreshes.
- **A `bank_connections` table with a `credential_ref`.** One row per bank
  account holds the provider, its account id, the credential ref (bound to
  the organization, as `ai_provider_keys` does), the consent end, the cursor
  and the last sync. No token reaches a table. Only functions touch it: the
  table grants nothing to `authenticated`.
- **Consent renewal is an event.** `notify_bank_consents(within_days)`, for the
  service role, records `bank_connection.renewal_requested` once per consent and
  marks ended consents `expired`. A new `consentExpiresAt` re-arms it.
- **Dedupe across sources in `import_bank_statement`.** Beyond the
  `(account, external_id)` key, a transaction is skipped when an earlier
  statement of the account holds one with the same booking day and amount and
  the same end-to-end id or structured reference, or, when neither side has a
  reference, the same counterparty IBAN and remittance. Rows of the same
  statement never collapse into each other. No column is added: the
  comparison uses the stored references.

## Consequences

- The fallback match without a reference can drop a real second payment of the
  same amount, day, counterparty and text, if an earlier statement has one. A
  bank that sends neither reference nor distinct remittance for such payments
  is the only case; the feed's own `externalId` still separates two pages of
  the same feed.
- The consent end is 180 days after the link unless a provider says
  otherwise. Ponto's documentation must be checked live for an account-level
  expiry (see the banking docs page).
