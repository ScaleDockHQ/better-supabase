import type { AsyncResult } from "../../core/result.ts";
import type { CredentialRef } from "../../credentials/provider.ts";
import type { BankFeedAccount } from "./feed.ts";
import type { BankDate, BankTransactionInput } from "./statement.ts";

import { portOf } from "../../core/block-helpers.ts";

/** Where to send the account holder to consent, and what to keep meanwhile. */
export interface BankLinkStart {
  /** The provider's consent page. Redirect the browser there. */
  readonly redirectUrl: string;
  /** The `state` the callback must carry back. */
  readonly state: string;
  /**
   * Secret data the provider needs to finish the link, such as a PKCE verifier.
   * Keep it server-side (a signed cookie or a session row) until the callback;
   * never send it to the browser unprotected.
   */
  readonly session: string;
}

/** What a finished link or consent renewal leaves behind. */
export interface BankLinkResult {
  /** Names the provider's tokens in a credential provider. */
  readonly credentialRef: CredentialRef;
  /** The accounts the holder shared. */
  readonly accounts: readonly BankFeedAccount[];
  /**
   * When the consent ends, an ISO 8601 timestamp; the provider's own value, or
   * 180 days on, the PSD2 limit, when it gives none.
   */
  readonly consentExpiresAt: string;
}

/** The link the provider reads from: one bank account of one consent. */
export interface BankProviderConnection {
  /** The provider's id of the account. */
  readonly providerRef: string;
  readonly credentialRef: CredentialRef;
}

/** One page of booked transactions. */
export interface BankFeedPage {
  readonly transactions: readonly BankTransactionInput[];
  /** Pass it back as `cursor` for the next page; absent on the last page. */
  readonly nextCursor?: string;
}

/**
 * A bank aggregator behind account linking, consent renewal and a paged
 * transaction feed. Versioned: a breaking change ships a new `apiVersion`.
 * better-supabase ships one adapter (`pontoProvider`); `Banking` drives any
 * implementation. The provider keeps its tokens in a credential provider, so no
 * token reaches a table.
 */
export interface BankFeedProvider {
  readonly apiVersion: 1;
  /** The provider's name, such as `ponto`. It is stored on the connection. */
  readonly name: string;
  /**
   * Starts a consent. `credentialRef` is where the provider will store the
   * tokens once the holder consents; it must be bound to the organization
   * (`tenantCredentialRef`).
   */
  startLink(input: {
    readonly credentialRef: CredentialRef;
    readonly redirectUri: string;
    readonly state?: string;
  }): AsyncResult<BankLinkStart>;
  /** Finishes a consent from the callback request the provider sent back. */
  finishLink(input: {
    readonly credentialRef: CredentialRef;
    readonly callback: URL | string;
    readonly session: string;
    readonly state: string;
  }): AsyncResult<BankLinkResult>;
  /**
   * Starts a new consent for an existing connection, before the old one ends.
   * Finish it with `finishLink`.
   */
  renewConsent(input: {
    readonly connection: BankProviderConnection;
    readonly redirectUri: string;
    readonly state?: string;
  }): AsyncResult<BankLinkStart>;
  /**
   * The booked transactions of the account, newest first, one page per call.
   * `since` stops the feed at that day; `cursor` continues a feed.
   */
  transactions(input: {
    readonly connection: BankProviderConnection;
    readonly since?: BankDate;
    readonly cursor?: string;
  }): AsyncResult<BankFeedPage>;
}

/** Checks the provider's `apiVersion` before `Banking` uses it. */
export function bankFeedProviderOf(
  provider: BankFeedProvider,
): BankFeedProvider {
  portOf(
    `bank feed provider "${provider.name}"`,
    "bank feed provider",
    provider,
  );

  return provider;
}
