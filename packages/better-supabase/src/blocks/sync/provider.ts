/** How a provider call failed; the block decides the retry from it. */
export type SyncErrorKind =
  | "transient"
  | "rate_limited"
  | "unauthorized"
  | "conflict"
  | "permanent";

/** What a provider knows about the remote side of a conflict. */
export interface SyncRemoteState {
  readonly id?: string;
  readonly version?: string;
  /** ISO timestamp of the remote record's last change. */
  readonly updatedAt?: string;
  readonly data?: unknown;
}

export interface SyncProviderErrorOptions {
  readonly kind: SyncErrorKind;
  readonly code?: string;
  /** Seconds the provider asks to wait, from a `Retry-After` header. */
  readonly retryAfterSeconds?: number;
  /**
   * `connection` for a rate limit that covers the whole account, which holds
   * back every record of the connection. Default `record`.
   */
  readonly scope?: "record" | "connection";
  /** The remote record, for a `conflict`. */
  readonly remote?: SyncRemoteState;
  readonly cause?: unknown;
}

/** What a provider throws. Any other error counts as `transient`. */
export class SyncProviderError extends Error {
  readonly kind: SyncErrorKind;
  readonly code: string | undefined;
  readonly retryAfterSeconds: number | undefined;
  readonly scope: "record" | "connection";
  readonly remote: SyncRemoteState | undefined;

  constructor(message: string, options: SyncProviderErrorOptions) {
    super(
      message,
      options.cause === undefined ? undefined : { cause: options.cause },
    );
    this.name = "SyncProviderError";
    this.kind = options.kind;
    this.code = options.code;
    this.retryAfterSeconds = options.retryAfterSeconds;
    this.scope = options.scope ?? "record";
    this.remote = options.remote;
  }
}

/** A connection as the provider sees it. */
export interface SyncConnectionInfo {
  readonly id: string;
  readonly organizationId: string;
  readonly provider: string;
  /** The reference to the secret; resolve it with your credential provider. */
  readonly credentialRef: Readonly<Record<string, unknown>> | null;
  readonly scopes: readonly string[];
  readonly settings: Readonly<Record<string, unknown>>;
  readonly conflictPolicy: Readonly<Record<string, SyncConflictPolicy>>;
  readonly termsAcceptedAt: string | undefined;
}

/** What `push` receives for one record. */
export interface SyncPushRequest {
  readonly connection: SyncConnectionInfo;
  readonly entity: string;
  readonly localId: string;
  /** The remote id when the record was synced before: update, don't create. */
  readonly remoteId: string | undefined;
  readonly remoteVersion: string | undefined;
  /** The record's data, as the app's `load` returned it. */
  readonly payload: unknown;
  /**
   * Stable for the same record and content, so a retried push can pass it to
   * the provider as an idempotency key and create nothing twice.
   */
  readonly idempotencyKey: string;
  readonly attempt: number;
  /**
   * Set when the conflict policy chose the local record: overwrite the remote
   * one.
   */
  readonly force: boolean;
}

export interface SyncPushResult {
  readonly remoteId: string;
  readonly remoteVersion?: string;
}

export interface SyncPullItem {
  readonly entity: string;
  readonly remoteId: string;
  readonly remoteVersion?: string;
  readonly data: unknown;
}

export interface SyncPullPage {
  readonly items: readonly SyncPullItem[];
  /** Where the next page starts; stored per stream when the page is applied. */
  readonly cursor: unknown;
  readonly done: boolean;
}

export interface SyncPullRequest {
  readonly connection: SyncConnectionInfo;
  readonly stream: string;
  /** The stored cursor, or null for the first page. */
  readonly cursor: unknown;
}

export interface SyncWebhookRequest {
  readonly connection: SyncConnectionInfo;
  readonly headers: Readonly<Record<string, string | undefined>>;
  readonly body: string;
}

export interface SyncWebhookEvent {
  /** The provider's delivery id, which de-duplicates a repeated delivery. */
  readonly key: string;
  readonly entity?: string;
  readonly remoteId?: string;
  readonly data?: unknown;
}

/**
 * The port an accounting connector or any other outside system implements
 * (`apiVersion: 1`). `push` and the optional `pull` and `verifyWebhook` throw a
 * `SyncProviderError` to say how a call failed.
 */
export interface SyncProvider {
  readonly apiVersion: 1;
  readonly name: string;
  /** The entities the provider syncs, for pickers. */
  readonly entities?: readonly string[];
  /**
   * Terms the customer must accept before the connection syncs, such as the
   * provider's partner terms. `run` refuses a connection that has not accepted
   * them.
   */
  readonly terms?: { readonly version: string; readonly url?: string };
  /** What the provider allows, so the runner stays inside it. */
  readonly limits?: {
    /** Records per `claim`, at most. */
    readonly batch?: number;
    /** Pushes in flight at once. Default 1. */
    readonly concurrency?: number;
  };
  push(request: SyncPushRequest): Promise<SyncPushResult>;
  pull?(request: SyncPullRequest): Promise<SyncPullPage>;
  verifyWebhook?(request: SyncWebhookRequest): Promise<SyncWebhookEvent | null>;
}

/** Who wins when both sides changed a record. */
export type SyncConflictPolicy =
  | "local_wins"
  | "remote_wins"
  | "last_write_wins";

export type SyncConflictDecision = "push_local" | "accept_remote";

/**
 * What a conflict policy decides. `last_write_wins` compares the two change
 * times; the local side wins a tie and when a time is missing.
 */
export function resolveConflict(
  policy: SyncConflictPolicy,
  local: { readonly updatedAt?: string },
  remote: { readonly updatedAt?: string },
): SyncConflictDecision {
  switch (policy) {
    case "local_wins": {
      return "push_local";
    }

    case "remote_wins": {
      return "accept_remote";
    }

    case "last_write_wins": {
      const localAt = Date.parse(local.updatedAt ?? "");
      const remoteAt = Date.parse(remote.updatedAt ?? "");

      return Number.isNaN(localAt) ||
        Number.isNaN(remoteAt) ||
        localAt >= remoteAt
        ? "push_local"
        : "accept_remote";
    }

    default: {
      const never: never = policy;

      return never;
    }
  }
}

/**
 * Retry delay in seconds after `attempt` failed tries: the provider's own
 * `retryAfterSeconds`, or `baseSeconds` doubled per try up to `maxSeconds`. The
 * SQL module computes the same delay.
 */
export function backoffSeconds(
  attempt: number,
  options: {
    readonly baseSeconds?: number;
    readonly maxSeconds?: number;
    readonly retryAfterSeconds?: number;
  } = {},
): number {
  const { baseSeconds = 30, maxSeconds = 3600, retryAfterSeconds } = options;

  if (retryAfterSeconds !== undefined) {
    return Math.min(Math.max(Math.ceil(retryAfterSeconds), 1), 86_400);
  }

  return Math.min(
    baseSeconds * 2 ** Math.min(Math.max(attempt - 1, 0), 20),
    maxSeconds,
  );
}
