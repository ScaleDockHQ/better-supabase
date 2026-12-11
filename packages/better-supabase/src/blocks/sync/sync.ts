import type {
  BlockFields,
  ExtraFields,
  FieldsOf,
} from "../../core/block-fields.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTenantOptions } from "../../core/block-tenant.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { IdempotencyClaims } from "../../core/idempotent-write.ts";
import type { Logger } from "../../core/logger.ts";
import type { Result } from "../../core/result.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { BlockTemporalOptions } from "../shared.ts";
import type {
  SyncConflictPolicy,
  SyncConnectionInfo,
  SyncErrorKind,
  SyncProvider,
  SyncPullItem,
  SyncPushResult,
  SyncWebhookEvent,
} from "./provider.ts";

import { blockFields } from "../../core/block-fields.ts";
import {
  instantOf,
  nullableText,
  optionalInstant,
} from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { dbError } from "../../core/errors.ts";
import { isRecord } from "../../core/guards.ts";
import { idempotentCall } from "../../core/idempotent-write.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import {
  applyTemporal,
  blockCall,
  recordOf,
  recordsOf,
  textOf,
} from "../shared.ts";
import { resolveConflict, SyncProviderError } from "./provider.ts";

export type SyncConnectionStatus =
  | "active"
  | "paused"
  | "needs_auth"
  | "disabled";

export type SyncStatus =
  | "pending"
  | "syncing"
  | "synced"
  | "failed"
  | "conflict"
  | "skipped";

export type SyncDirection = "push" | "pull";

/** A connection. The credential reference is never part of a read. */
export interface SyncConnection<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly provider: string;
  readonly name: string;
  readonly status: SyncConnectionStatus;
  readonly hasCredential: boolean;
  readonly scopes: readonly string[];
  readonly settings: Readonly<Record<string, unknown>>;
  readonly conflictPolicy: Readonly<Record<string, SyncConflictPolicy>>;
  readonly termsAcceptedAt: Temporal.Instant | undefined;
  readonly termsAcceptedBy: string | undefined;
  readonly blockedUntil: Temporal.Instant | undefined;
  readonly lastSyncedAt: Temporal.Instant | undefined;
  readonly lastError: string | undefined;
  /** Records per status. */
  readonly counts: Readonly<Record<string, number>>;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  readonly fields: F;
}

export interface ConnectSyncInput<F extends object = Record<never, never>> {
  readonly provider: string;
  readonly name?: string;
  /** A reference to the secret in your credential provider, never the secret. */
  readonly credentialRef?: Readonly<Record<string, unknown>>;
  readonly scopes?: readonly string[];
  readonly settings?: Readonly<Record<string, unknown>>;
  readonly conflictPolicy?: Readonly<Record<string, SyncConflictPolicy>>;
  /** The customer accepted the provider's terms. */
  readonly acceptTerms?: boolean;
  readonly fields?: ExtraFields<F>;
  /**
   * The `updatedAt` you read. When the connection changed since, `connect`
   * fails with a `conflict` (`STALE_WRITE`) instead of overwriting it.
   */
  readonly expectedVersion?: Temporal.Instant | undefined;
  /** Makes a retry return the first result (`idempotency` option). */
  readonly idempotencyKey?: string | undefined;
}

/** The sync status of one record. */
export interface SyncState {
  readonly id: string;
  readonly organizationId: string;
  readonly connectionId: string;
  readonly entity: string;
  readonly localId: string;
  readonly direction: SyncDirection;
  readonly status: SyncStatus;
  readonly payloadHash: string;
  readonly attempts: number;
  readonly maxAttempts: number;
  readonly nextAttemptAt: Temporal.Instant;
  readonly remoteId: string | undefined;
  readonly lastError: string | undefined;
  readonly lastErrorCode: string | undefined;
  readonly syncedAt: Temporal.Instant | undefined;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  /** Only `request` sets it: false when the same content had already synced. */
  readonly queued: boolean | undefined;
}

export interface SyncIdMap {
  readonly id: string;
  readonly organizationId: string;
  readonly connectionId: string;
  readonly entity: string;
  readonly localId: string;
  readonly remoteId: string;
  readonly remoteVersion: string | undefined;
  readonly contentHash: string | undefined;
  readonly syncedAt: Temporal.Instant;
}

/** A record a worker claimed. */
export interface ClaimedSyncState {
  readonly id: string;
  readonly organizationId: string;
  readonly connectionId: string;
  readonly entity: string;
  readonly localId: string;
  readonly direction: SyncDirection;
  readonly payloadHash: string;
  readonly attempt: number;
  readonly maxAttempts: number;
  readonly claim: string;
  readonly idempotencyKey: string;
  readonly remoteId: string | undefined;
  readonly remoteVersion: string | undefined;
}

export interface SyncRequestInput {
  readonly connectionId: string;
  readonly entity: string;
  readonly localId: string;
  /** A hash of the record's content: the same hash that synced is a no-op. */
  readonly payloadHash: string;
  readonly direction?: SyncDirection;
}

export interface SyncErrorDetail {
  readonly kind: SyncErrorKind;
  readonly code?: string;
  readonly message?: string;
  readonly retryAfterSeconds?: number;
  readonly scope?: "record" | "connection";
}

/** What `load` returns for a claimed record. */
export interface LoadedRecord {
  readonly payload: unknown;
  /** The hash of the content that is sent. Defaults to the claimed hash. */
  readonly hash?: string;
  /** The local record's last change, for `last_write_wins`. */
  readonly updatedAt?: string;
}

export interface SyncRunOptions {
  readonly connectionId: string;
  readonly provider: SyncProvider;
  /**
   * Reads the record as it is now. Return null when it no longer exists; the
   * state then fails for good.
   */
  readonly load: (state: ClaimedSyncState) => Promise<LoadedRecord | null>;
  /**
   * Called with the remote record when the policy `remote_wins` (or
   * `last_write_wins`) took the remote side, so the app can store it locally.
   */
  readonly onRemote?: (
    state: ClaimedSyncState,
    remote: {
      readonly id?: string;
      readonly version?: string;
      readonly data?: unknown;
    },
  ) => Promise<void>;
  readonly batch?: number;
  readonly lease?: number;
}

export interface SyncRunSummary {
  readonly claimed: number;
  readonly synced: number;
  readonly retried: number;
  readonly failed: number;
  readonly conflicts: number;
  /** True when the connection was held back or not active, so nothing ran. */
  readonly skipped: boolean;
}

export interface SyncPullOptions {
  readonly connectionId: string;
  readonly provider: SyncProvider;
  readonly stream: string;
  /**
   * Stores one pulled record locally. Return its local id to map it to the
   * remote record.
   */
  readonly apply: (
    item: SyncPullItem,
    connection: SyncConnectionInfo,
  ) => Promise<{ readonly localId: string } | undefined>;
  readonly maxPages?: number;
}

export interface SyncPullSummary {
  readonly pages: number;
  readonly items: number;
  readonly done: boolean;
}

export interface SyncWebhookResult {
  /** True when this delivery was handled before. */
  readonly duplicate: boolean;
  readonly event: SyncWebhookEvent | null;
}

export interface SyncOptions<S extends StandardSchemaV1 | undefined = undefined>
  extends BlockTemporalOptions, BlockTenantOptions {
  readonly transport: BlockTransport;
  /** The module schema, or its API schema. */
  readonly schema?: string;
  /** A Standard Schema for the connection's extra columns. */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Sync<FieldsOf<S>>>>;
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
  /** Claims `idempotencyKey`s: `createIdempotency(...)`. */
  readonly idempotency?: IdempotencyClaims | undefined;
}

export interface Sync<F extends object = Record<never, never>> {
  /** Creates a connection, or updates the one with this provider and name. */
  connect(input: ConnectSyncInput<F>): AsyncResult<SyncConnection<F>>;
  setStatus(input: {
    readonly id: string;
    readonly status: "active" | "paused" | "disabled";
    /** The `updatedAt` you read; a changed connection fails with `STALE_WRITE`. */
    readonly expectedVersion?: Temporal.Instant | undefined;
  }): AsyncResult<SyncConnection<F>>;
  /**
   * Deletes a connection with its id maps and states, and returns the
   * credential reference it held, so you can revoke the secret.
   */
  disconnect(
    id: string,
  ): AsyncResult<{
    readonly credentialRef: Readonly<Record<string, unknown>> | null;
  }>;
  getConnection(id: string): AsyncResult<SyncConnection<F> | null>;
  listConnections(): AsyncResult<readonly SyncConnection<F>[]>;
  /** Queues a record for sync. The content that already synced is a no-op. */
  request(input: SyncRequestInput): AsyncResult<SyncState>;
  states(options?: {
    readonly connectionId?: string;
    readonly status?: SyncStatus;
    readonly entity?: string;
    readonly limit?: number;
  }): AsyncResult<readonly SyncState[]>;
  state(input: {
    readonly connectionId: string;
    readonly entity: string;
    readonly localId: string;
    readonly direction?: SyncDirection;
  }): AsyncResult<SyncState | null>;
  /** Retries a failed or conflicting record, or skips it for good. */
  resolve(input: {
    readonly id: string;
    readonly resolution: "retry" | "skip";
  }): AsyncResult<SyncState>;
  lookupId(input: {
    readonly connectionId: string;
    readonly entity: string;
    readonly localId?: string;
    readonly remoteId?: string;
  }): AsyncResult<SyncIdMap | null>;
  linkId(input: {
    readonly connectionId: string;
    readonly entity: string;
    readonly localId: string;
    readonly remoteId: string;
    readonly remoteVersion?: string;
    readonly contentHash?: string;
  }): AsyncResult<SyncIdMap>;
  /**
   * Service role: the connection as a provider reads it, with the credential
   * reference.
   */
  credential(
    connectionId: string,
  ): AsyncResult<
    SyncConnectionInfo & { readonly status: SyncConnectionStatus }
  >;
  /** Service role: takes the records that are due. */
  claim(input: {
    readonly connectionId: string;
    readonly batch?: number;
    readonly lease?: number;
  }): AsyncResult<readonly ClaimedSyncState[]>;
  /** Service role: records a successful sync of a claimed record. */
  complete(input: {
    readonly state: ClaimedSyncState;
    readonly result: SyncPushResult & { readonly pushedHash?: string };
  }): AsyncResult<SyncState>;
  /** Service role: records a failed attempt; the SQL module schedules the retry. */
  fail(input: {
    readonly state: ClaimedSyncState;
    readonly failure: SyncErrorDetail;
  }): AsyncResult<SyncState>;
  /** Service role: a failure of the connection, such as a refused pull. */
  reportError(input: {
    readonly connectionId: string;
    readonly failure: Omit<SyncErrorDetail, "scope" | "code">;
  }): AsyncResult<SyncConnection<F>>;
  /** Service role: the connections that have work to claim now. */
  due(options?: {
    readonly limit?: number;
  }): AsyncResult<
    readonly {
      readonly connectionId: string;
      readonly organizationId: string;
      readonly provider: string;
    }[]
  >;
  cursor(input: {
    readonly connectionId: string;
    readonly stream: string;
  }): AsyncResult<unknown>;
  advanceCursor(input: {
    readonly connectionId: string;
    readonly stream: string;
    readonly cursor: unknown;
  }): AsyncResult<boolean>;
  /** Service role: true the first time a delivery key is seen. */
  recordWebhook(input: {
    readonly connectionId: string;
    readonly key: string;
  }): AsyncResult<boolean>;
  /**
   * Service role: claims the due records of a connection, loads each, pushes it
   * through the provider and records the outcome. A record that fails does not
   * stop the others: a rate limit retries that record after its delay, or the
   * whole connection when the provider says so.
   */
  run(input: SyncRunOptions): AsyncResult<SyncRunSummary>;
  /** Service role: pulls a stream page by page from its stored cursor. */
  pull(input: SyncPullOptions): AsyncResult<SyncPullSummary>;
  /** Service role: verifies a webhook and drops a delivery handled before. */
  handleWebhook(input: {
    readonly connectionId: string;
    readonly provider: SyncProvider;
    readonly headers: Readonly<Record<string, string | undefined>>;
    readonly body: string;
  }): AsyncResult<SyncWebhookResult>;
}

const CONNECTION_STATUSES: readonly SyncConnectionStatus[] = [
  "active",
  "paused",
  "needs_auth",
  "disabled",
];

const STATUSES: readonly SyncStatus[] = [
  "pending",
  "syncing",
  "synced",
  "failed",
  "conflict",
  "skipped",
];

const POLICIES: readonly SyncConflictPolicy[] = [
  "local_wins",
  "remote_wins",
  "last_write_wins",
];

function policiesOf(value: unknown): Record<string, SyncConflictPolicy> {
  const found: Record<string, SyncConflictPolicy> = {};

  if (!isRecord(value)) {
    return found;
  }

  for (const [entity, policy] of Object.entries(value)) {
    const known = POLICIES.find((candidate) => candidate === policy);

    if (known !== undefined) {
      found[entity] = known;
    }
  }

  return found;
}

function countsOf(value: unknown): Record<string, number> {
  return isRecord(value)
    ? Object.fromEntries(
        Object.entries(value).map(([status, n]) => [status, Number(n)]),
      )
    : {};
}

function connectionOf(value: unknown): SyncConnection {
  const row = recordOf(value, "sync connection");

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    provider: textOf(row["provider"]),
    name: textOf(row["name"]),
    status:
      CONNECTION_STATUSES.find((known) => known === row["status"]) ??
      "needs_auth",
    hasCredential: row["hasCredential"] === true,
    scopes: Array.isArray(row["scopes"])
      ? row["scopes"].map((scope: unknown) => textOf(scope))
      : [],
    settings: isRecord(row["settings"]) ? row["settings"] : {},
    conflictPolicy: policiesOf(row["conflictPolicy"]),
    termsAcceptedAt: optionalInstant(row["termsAcceptedAt"]),
    termsAcceptedBy: nullableText(row["termsAcceptedBy"]) ?? undefined,
    blockedUntil: optionalInstant(row["blockedUntil"]),
    lastSyncedAt: optionalInstant(row["lastSyncedAt"]),
    lastError: nullableText(row["lastError"]) ?? undefined,
    counts: countsOf(row["counts"]),
    createdAt: instantOf(row["createdAt"]),
    updatedAt: instantOf(row["updatedAt"]),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
  };
}

function stateOf(value: unknown): SyncState {
  const row = recordOf(value, "sync state");

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    connectionId: textOf(row["connectionId"]),
    entity: textOf(row["entity"]),
    localId: textOf(row["localId"]),
    direction: row["direction"] === "pull" ? "pull" : "push",
    status: STATUSES.find((known) => known === row["status"]) ?? "pending",
    payloadHash: textOf(row["payloadHash"]),
    attempts: Number(row["attempts"]),
    maxAttempts: Number(row["maxAttempts"]),
    nextAttemptAt: instantOf(row["nextAttemptAt"]),
    remoteId: nullableText(row["remoteId"]) ?? undefined,
    lastError: nullableText(row["lastError"]) ?? undefined,
    lastErrorCode: nullableText(row["lastErrorCode"]) ?? undefined,
    syncedAt: optionalInstant(row["syncedAt"]),
    createdAt: instantOf(row["createdAt"]),
    updatedAt: instantOf(row["updatedAt"]),
    queued: typeof row["queued"] === "boolean" ? row["queued"] : undefined,
  };
}

function idMapOf(value: unknown): SyncIdMap {
  const row = recordOf(value, "sync id map");

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    connectionId: textOf(row["connectionId"]),
    entity: textOf(row["entity"]),
    localId: textOf(row["localId"]),
    remoteId: textOf(row["remoteId"]),
    remoteVersion: nullableText(row["remoteVersion"]) ?? undefined,
    contentHash: nullableText(row["contentHash"]) ?? undefined,
    syncedAt: instantOf(row["syncedAt"]),
  };
}

function claimedOf(value: unknown): ClaimedSyncState {
  const row = recordOf(value, "claim_sync_states");

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    connectionId: textOf(row["connectionId"]),
    entity: textOf(row["entity"]),
    localId: textOf(row["localId"]),
    direction: row["direction"] === "pull" ? "pull" : "push",
    payloadHash: textOf(row["payloadHash"]),
    attempt: Number(row["attempt"]),
    maxAttempts: Number(row["maxAttempts"]),
    claim: textOf(row["claim"]),
    idempotencyKey: textOf(row["idempotencyKey"]),
    remoteId: nullableText(row["remoteId"]) ?? undefined,
    remoteVersion: nullableText(row["remoteVersion"]) ?? undefined,
  };
}

function infoOf(
  value: unknown,
): SyncConnectionInfo & { readonly status: SyncConnectionStatus } {
  const row = recordOf(value, "get_sync_credential");

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    provider: textOf(row["provider"]),
    status:
      CONNECTION_STATUSES.find((known) => known === row["status"]) ??
      "needs_auth",
    credentialRef: isRecord(row["credentialRef"]) ? row["credentialRef"] : null,
    scopes: Array.isArray(row["scopes"])
      ? row["scopes"].map((scope: unknown) => textOf(scope))
      : [],
    settings: isRecord(row["settings"]) ? row["settings"] : {},
    conflictPolicy: policiesOf(row["conflictPolicy"]),
    termsAcceptedAt: optionalInstant(row["termsAcceptedAt"])?.toString(),
  };
}

const SUMMARY: SyncRunSummary = {
  claimed: 0,
  synced: 0,
  retried: 0,
  failed: 0,
  conflicts: 0,
  skipped: true,
};

function failureOf(error: unknown): SyncErrorDetail {
  if (error instanceof SyncProviderError) {
    return {
      kind: error.kind,
      ...(error.code === undefined ? {} : { code: error.code }),
      message: error.message,
      ...(error.retryAfterSeconds === undefined
        ? {}
        : { retryAfterSeconds: error.retryAfterSeconds }),
      scope: error.scope,
    };
  }

  return {
    kind: "transient",
    message: error instanceof Error ? error.message : String(error),
  };
}

/** The `sync` SQL module as typed calls, with a runner for a provider. */
export function createSync<S extends StandardSchemaV1 | undefined = undefined>(
  options: SyncOptions<S>,
): Sync<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);
  const fields: BlockFields<F> = blockFields(options.fields, "sync fields");

  const client: Sync<F> = {
    connect: (input) =>
      tenant().andThen((organizationId) =>
        fields.args(input.fields).andThen((checked) => {
          const sent = {
            tenant: organizationId,
            provider: input.provider,
            name: input.name ?? "default",
            credential_ref: input.credentialRef ?? null,
            scopes: [...(input.scopes ?? [])],
            settings: input.settings ?? {},
            conflict_policy: input.conflictPolicy ?? {},
            accept_terms: input.acceptTerms ?? false,
            ...(input.expectedVersion === undefined
              ? {}
              : { expected_version: input.expectedVersion.toString() }),
            ...(checked === undefined ? {} : { fields: checked }),
          };

          return idempotentCall({
            claims: options.idempotency,
            key: input.idempotencyKey,
            scope: organizationId,
            name: "connect_sync",
            args: sent,
            run: () => call("connect_sync", sent, (value) => value),
            decode: connectionOf,
          }).andThen(fields.row);
        }),
      ),
    setStatus: ({ id, status, expectedVersion }) =>
      call(
        "set_sync_connection_status",
        {
          connection_id: id,
          status,
          ...(expectedVersion === undefined
            ? {}
            : { expected_version: expectedVersion.toString() }),
        },
        connectionOf,
      ).andThen(fields.row),
    disconnect: (id) =>
      call("delete_sync_connection", { connection_id: id }, (value) => {
        const row = recordOf(value, "delete_sync_connection");

        return {
          credentialRef: isRecord(row["credentialRef"])
            ? row["credentialRef"]
            : null,
        };
      }),
    getConnection: (id) =>
      call("get_sync_connection", { connection_id: id }, (value) =>
        value === null || value === undefined ? null : connectionOf(value),
      ).andThen((found) =>
        found === null ? AsyncResult.ok(null) : fields.row(found),
      ),
    listConnections: () =>
      tenant().andThen((organizationId) =>
        call("list_sync_connections", { tenant: organizationId }, (value) =>
          recordsOf(value, "list_sync_connections").map(connectionOf),
        ).andThen(fields.rows),
      ),
    request: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "request_sync",
          {
            tenant: organizationId,
            connection_id: input.connectionId,
            entity: input.entity,
            local_id: input.localId,
            payload_hash: input.payloadHash,
            direction: input.direction ?? "push",
          },
          stateOf,
        ),
      ),
    states: (list = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_sync_states",
          {
            tenant: organizationId,
            connection_id: list.connectionId ?? null,
            status: list.status ?? null,
            entity: list.entity ?? null,
            max_rows: list.limit ?? 100,
          },
          (value) => recordsOf(value, "list_sync_states").map(stateOf),
        ),
      ),
    state: ({ connectionId, entity, localId, direction = "push" }) =>
      call(
        "get_sync_state",
        { connection_id: connectionId, entity, local_id: localId, direction },
        (value) =>
          value === null || value === undefined ? null : stateOf(value),
      ),
    resolve: ({ id, resolution }) =>
      call("resolve_sync_state", { state_id: id, resolution }, stateOf),
    lookupId: (input) =>
      call(
        "lookup_sync_id",
        {
          connection_id: input.connectionId,
          entity: input.entity,
          local_id: input.localId ?? null,
          remote_id: input.remoteId ?? null,
        },
        (value) =>
          value === null || value === undefined ? null : idMapOf(value),
      ),
    linkId: (input) =>
      call(
        "link_sync_id",
        {
          connection_id: input.connectionId,
          entity: input.entity,
          local_id: input.localId,
          remote_id: input.remoteId,
          remote_version: input.remoteVersion ?? null,
          content_hash: input.contentHash ?? null,
        },
        idMapOf,
      ),
    credential: (connectionId) =>
      call("get_sync_credential", { connection_id: connectionId }, infoOf),
    claim: ({ connectionId, batch, lease }) =>
      call(
        "claim_sync_states",
        {
          connection_id: connectionId,
          batch: batch ?? 10,
          lease: lease ?? 300,
        },
        (value) => recordsOf(value, "claim_sync_states").map(claimedOf),
      ),
    complete: ({ state, result }) =>
      call(
        "complete_sync_state",
        {
          state_id: state.id,
          claim: state.claim,
          remote_id: result.remoteId,
          remote_version: result.remoteVersion ?? null,
          pushed_hash: result.pushedHash ?? null,
        },
        stateOf,
      ),
    fail: ({ state, failure }) =>
      call(
        "fail_sync_state",
        {
          state_id: state.id,
          claim: state.claim,
          kind: failure.kind,
          code: failure.code ?? null,
          message: failure.message ?? null,
          retry_after_seconds: failure.retryAfterSeconds ?? null,
          scope: failure.scope ?? "record",
        },
        stateOf,
      ),
    reportError: ({ connectionId, failure }) =>
      call(
        "report_sync_connection_error",
        {
          connection_id: connectionId,
          kind: failure.kind,
          message: failure.message ?? null,
          retry_after_seconds: failure.retryAfterSeconds ?? null,
        },
        connectionOf,
      ).andThen(fields.row),
    due: (due = {}) =>
      call("due_sync_connections", { max_rows: due.limit ?? 50 }, (value) =>
        recordsOf(value, "due_sync_connections").map((row) => ({
          connectionId: textOf(row["connectionId"]),
          organizationId: textOf(row["organizationId"]),
          provider: textOf(row["provider"]),
        })),
      ),
    cursor: ({ connectionId, stream }) =>
      call(
        "get_sync_cursor",
        { connection_id: connectionId, stream },
        (value): unknown => value ?? null,
      ),
    advanceCursor: ({ connectionId, stream, cursor }) =>
      call(
        "advance_sync_cursor",
        { connection_id: connectionId, stream, cursor: cursor ?? null },
        Boolean,
      ),
    recordWebhook: ({ connectionId, key }) =>
      call(
        "record_sync_webhook",
        { connection_id: connectionId, key },
        Boolean,
      ),
    run: (run) =>
      AsyncResult.from(async () => {
        const { connectionId, provider } = run;
        const info = await client.credential(connectionId);

        if (!info.ok) {
          return info;
        }

        if (info.data.status !== "active") {
          return ok(SUMMARY);
        }

        if (
          provider.terms !== undefined &&
          info.data.termsAcceptedAt === undefined
        ) {
          return err(
            dbError(
              "raised",
              `the connection has not accepted the terms of ${provider.name}`,
              { hint: "SYNC_TERMS_NOT_ACCEPTED" },
            ),
          );
        }

        const batch = Math.min(
          run.batch ?? provider.limits?.batch ?? 10,
          provider.limits?.batch ?? 200,
        );

        const claimed = await client.claim({
          connectionId,
          batch,
          ...(run.lease === undefined ? {} : { lease: run.lease }),
        });

        if (!claimed.ok) {
          return claimed;
        }

        const totals = { synced: 0, retried: 0, failed: 0, conflicts: 0 };
        let broken: Result<never> | undefined;

        const record = async (
          state: ClaimedSyncState,
          failure: SyncErrorDetail,
        ): Promise<void> => {
          const failed = await client.fail({ state, failure });

          if (!failed.ok) {
            broken = failed;

            return;
          }

          if (failed.data.status === "failed") {
            totals.failed += 1;
          } else if (failed.data.status === "conflict") {
            totals.conflicts += 1;
          } else {
            totals.retried += 1;
          }
        };

        const push = async (state: ClaimedSyncState): Promise<void> => {
          let loaded: LoadedRecord | null;

          try {
            loaded = await run.load(state);
          } catch (error) {
            await record(state, failureOf(error));

            return;
          }

          if (loaded === null) {
            await record(state, {
              kind: "permanent",
              code: "record_not_found",
              message: "the local record no longer exists",
            });

            return;
          }

          const hash = loaded.hash ?? state.payloadHash;
          let force = false;
          let remoteId = state.remoteId;
          let remoteVersion = state.remoteVersion;

          for (;;) {
            try {
              const pushed = await provider.push({
                connection: info.data,
                entity: state.entity,
                localId: state.localId,
                remoteId,
                remoteVersion,
                payload: loaded.payload,
                idempotencyKey: state.idempotencyKey,
                attempt: state.attempt,
                force,
              });

              const done = await client.complete({
                state,
                result: { ...pushed, pushedHash: hash },
              });

              if (done.ok) {
                totals.synced += 1;
              } else {
                broken = done;
              }

              return;
            } catch (error) {
              const failure = failureOf(error);

              const remote =
                error instanceof SyncProviderError ? error.remote : undefined;

              const policy = info.data.conflictPolicy[state.entity];

              if (
                failure.kind === "conflict" &&
                policy !== undefined &&
                remote !== undefined &&
                !force
              ) {
                const decision = resolveConflict(
                  policy,
                  loaded.updatedAt === undefined
                    ? {}
                    : { updatedAt: loaded.updatedAt },
                  remote,
                );

                if (decision === "push_local") {
                  force = true;
                  remoteId = remote.id ?? remoteId;
                  remoteVersion = remote.version ?? remoteVersion;
                  continue;
                }

                try {
                  await run.onRemote?.(state, remote);
                } catch (hookError) {
                  await record(state, failureOf(hookError));

                  return;
                }

                const accepted = await client.complete({
                  state,
                  result: {
                    remoteId: remote.id ?? remoteId ?? state.localId,
                    ...(remote.version === undefined
                      ? {}
                      : { remoteVersion: remote.version }),
                    pushedHash: hash,
                  },
                });

                if (accepted.ok) {
                  totals.synced += 1;
                } else {
                  broken = accepted;
                }

                return;
              }

              await record(state, failure);

              return;
            }
          }
        };

        const width = Math.max(provider.limits?.concurrency ?? 1, 1);
        const queue = [...claimed.data];

        const worker = async (): Promise<void> => {
          for (
            let next = queue.shift();
            next !== undefined;
            next = queue.shift()
          ) {
            if (broken !== undefined) {
              return;
            }

            await push(next);
          }
        };

        await Promise.all(Array.from({ length: width }, worker));

        if (broken !== undefined) {
          return broken;
        }

        return ok({ claimed: claimed.data.length, ...totals, skipped: false });
      }),
    pull: (run) =>
      AsyncResult.from(async () => {
        const { connectionId, provider } = run;
        const pullPage = provider.pull?.bind(provider);

        if (pullPage === undefined) {
          return err(
            dbError("raised", `${provider.name} does not support pull`, {
              hint: "SYNC_PULL_UNSUPPORTED",
            }),
          );
        }

        const info = await client.credential(connectionId);

        if (!info.ok) {
          return info;
        }

        let pages = 0;
        let items = 0;
        let done = false;

        while (!done && pages < (run.maxPages ?? 50)) {
          const cursor = await client.cursor({
            connectionId,
            stream: run.stream,
          });

          if (!cursor.ok) {
            return cursor;
          }

          let page;

          try {
            page = await pullPage({
              connection: info.data,
              stream: run.stream,
              cursor: cursor.data,
            });
          } catch (error) {
            const failure = failureOf(error);

            const reported = await client.reportError({
              connectionId,
              failure: {
                kind: failure.kind === "conflict" ? "permanent" : failure.kind,
                ...(failure.message === undefined
                  ? {}
                  : { message: failure.message }),
                ...(failure.retryAfterSeconds === undefined
                  ? {}
                  : { retryAfterSeconds: failure.retryAfterSeconds }),
              },
            });

            return reported.ok
              ? err(
                  dbError("raised", failure.message ?? "the pull failed", {
                    hint: "SYNC_PULL_FAILED",
                  }),
                )
              : reported;
          }

          for (const item of page.items) {
            const applied = await run.apply(item, info.data);

            if (applied !== undefined) {
              const linked = await client.linkId({
                connectionId,
                entity: item.entity,
                localId: applied.localId,
                remoteId: item.remoteId,
                ...(item.remoteVersion === undefined
                  ? {}
                  : { remoteVersion: item.remoteVersion }),
              });

              if (!linked.ok) {
                return linked;
              }
            }

            items += 1;
          }

          const advanced = await client.advanceCursor({
            connectionId,
            stream: run.stream,
            cursor: page.cursor,
          });

          if (!advanced.ok) {
            return advanced;
          }

          pages += 1;
          done = page.done;
        }

        return ok({ pages, items, done });
      }),
    handleWebhook: (input) =>
      AsyncResult.from(async () => {
        const verify = input.provider.verifyWebhook?.bind(input.provider);

        if (verify === undefined) {
          return err(
            dbError("raised", `${input.provider.name} does not take webhooks`, {
              hint: "SYNC_WEBHOOK_UNSUPPORTED",
            }),
          );
        }

        const { connectionId } = input;
        const info = await client.credential(connectionId);

        if (!info.ok) {
          return info;
        }

        let event: SyncWebhookEvent | null;

        try {
          event = await verify({
            connection: info.data,
            headers: input.headers,
            body: input.body,
          });
        } catch (error) {
          return err(
            dbError(
              "raised",
              error instanceof Error
                ? error.message
                : "the webhook was refused",
              { hint: "SYNC_WEBHOOK_REFUSED" },
            ),
          );
        }

        if (event === null) {
          return ok({ duplicate: false, event: null });
        }

        const fresh = await client.recordWebhook({
          connectionId,
          key: event.key,
        });

        if (!fresh.ok) {
          return fresh;
        }

        return ok({ duplicate: !fresh.data, event: fresh.data ? event : null });
      }),
  };

  return withBlockHooks(client, options.hooks, {
    block: "sync",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
