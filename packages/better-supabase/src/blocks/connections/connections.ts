import type {
  BlockFields,
  ExtraFields,
  FieldsOf,
} from "../../core/block-fields.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { DbError, ErrorMapper } from "../../core/errors.ts";
import type { IdempotencyClaims } from "../../core/idempotent-write.ts";
import type { Logger } from "../../core/logger.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type {
  CredentialProvider,
  CredentialRef,
  CredentialSubject,
} from "../../credentials/provider.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import { blockFields } from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { dbError } from "../../core/errors.ts";
import { idempotentCall } from "../../core/idempotent-write.ts";
import { AsyncResult } from "../../core/result.ts";
import { revokeIfConfigured } from "../../credentials/compose.ts";
import {
  applyTemporal,
  blockCall,
  credentialRefOf,
  injectableOf,
  instantArg,
  instantOf,
  isRecord,
  notFoundError,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  stringsOf,
  textOf,
} from "../shared.ts";

/**
 * `reauthorize`: the provider refused the refresh and a person has to connect
 * the account again. `disabled`: switched off by an admin.
 */
export type ConnectionStatus = "active" | "reauthorize" | "disabled";

/** An account at an external provider. The token never leaves the server. */
export interface Connection<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  /** The member who connected their own account; unset for a tenant-wide one. */
  readonly userId: string | undefined;
  readonly provider: string;
  /** The provider's id of the account, such as an email address. */
  readonly accountId: string;
  readonly label: string | undefined;
  readonly scopes: readonly string[];
  readonly status: ConnectionStatus;
  /** Names the token in the credentials block or another `CredentialProvider`. */
  readonly credentialRef: CredentialRef | undefined;
  readonly tokenExpiresAt: Temporal.Instant | undefined;
  readonly lastRefreshedAt: Temporal.Instant | undefined;
  readonly lastError: string | undefined;
  readonly lastErrorAt: Temporal.Instant | undefined;
  readonly metadata: Readonly<Record<string, unknown>>;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
  /** The extra columns the app's schema adds, keyed by database name. */
  readonly fields: ExtraFields<F>;
}

/** What `connect` writes. Keys left out keep their value on an existing row. */
export interface ConnectionInput<F extends object = Record<never, never>> {
  readonly organizationId: string;
  readonly provider: string;
  readonly accountId: string;
  /** Connects the member's own account instead of a tenant-wide one. */
  readonly userId?: string;
  readonly label?: string | null;
  readonly scopes?: readonly string[];
  readonly status?: ConnectionStatus;
  readonly credentialRef?: CredentialRef | null;
  readonly tokenExpiresAt?: Temporal.Instant | null;
  readonly metadata?: Readonly<Record<string, unknown>>;
  readonly createdBy?: string;
  /** The extra columns to set, keyed by database name; others keep their value. */
  readonly fields?: Partial<F>;
  /**
   * The connection's `updatedAt` as you read it. The write is refused with a
   * `STALE_WRITE` conflict when the connection changed since (ADR 0809).
   */
  readonly expectedVersion?: Temporal.Instant | undefined;
  /** Runs a retried connect once; needs the `idempotency` option. */
  readonly idempotencyKey?: string | undefined;
}

/**
 * `failing`: the last run failed and the next waits out a backoff. `disabled`:
 * too many failures in a row; only `resetSync` starts it again.
 */
export type ConnectionSyncStatus = "idle" | "failing" | "disabled";

/** The sync state of one resource of a connection, such as one calendar. */
export interface ConnectionSync {
  readonly id: string;
  readonly organizationId: string;
  readonly connectionId: string;
  readonly resource: string;
  readonly targetType: string | undefined;
  readonly targetId: string | undefined;
  /** The provider's cursor or sync token after the last run that worked. */
  readonly cursor: string | undefined;
  /** The next run lists everything again. */
  readonly fullResync: boolean;
  readonly status: ConnectionSyncStatus;
  readonly lastRunAt: Temporal.Instant | undefined;
  readonly lastSuccessAt: Temporal.Instant | undefined;
  readonly lastError: string | undefined;
  readonly lastErrorAt: Temporal.Instant | undefined;
  /** Failures in a row since the last run that worked. */
  readonly failures: number;
  readonly nextAttemptAt: Temporal.Instant;
  readonly disabledAt: Temporal.Instant | undefined;
}

/** A sync run a worker holds until it completes or fails it. */
export interface ClaimedConnectionSync extends ConnectionSync {
  readonly claim: string;
}

/** A due sync, with its connection's provider. */
export interface DueConnectionSync extends ConnectionSync {
  readonly provider: string;
}

/** A connection whose refresh a worker holds. */
export interface ClaimedConnectionRefresh extends Connection {
  readonly claim: string;
}

/** Which local record an external item became. */
export interface ConnectionMapping {
  readonly externalId: string;
  readonly subjectType: string | undefined;
  readonly subjectId: string | undefined;
  readonly etag: string | undefined;
  readonly lastSeenAt: Temporal.Instant;
  /** When the provider reported the external item deleted. */
  readonly removedAt: Temporal.Instant | undefined;
}

/** A mapping `upsertMappings` changed. */
export interface ChangedConnectionMapping extends ConnectionMapping {
  readonly created: boolean;
  readonly deleted: boolean;
}

/** An item `changedMappings` says a sync has to apply. */
export interface PendingConnectionItem {
  readonly externalId: string;
  /** The local record of an earlier sync, when there is one. */
  readonly subjectType: string | undefined;
  readonly subjectId: string | undefined;
  /** The provider deleted it before. */
  readonly deleted: boolean;
}

/** What a sync applied for one external item. */
export interface ConnectionMappingWrite {
  readonly externalId: string;
  readonly etag?: string | null;
  readonly subjectType?: string;
  readonly subjectId?: string;
  /** The provider deleted the item. */
  readonly deleted?: boolean;
}

/** The backoff of failed sync runs. */
export interface ConnectionRetry {
  /** Failures in a row that disable a sync. Default 8. */
  readonly maxFailures?: number;
  /** The first delay; each failure doubles it. Default 60. */
  readonly baseDelaySeconds?: number;
  /** The longest delay. Default 21600 (six hours). */
  readonly maxDelaySeconds?: number;
}

/** What a refresh got from the provider. */
export interface ConnectionRefreshResult {
  readonly expiresAt?: Temporal.Instant;
  /** The new ref, when the provider rotated where the token lives. */
  readonly credentialRef?: CredentialRef;
}

/**
 * Refreshes a connection's token at its provider. Versioned (`apiVersion: 1`).
 * An `unauthorized` error, or one with the hint `CONNECTION_REAUTHORIZE`, means
 * the grant is gone and the connection waits for a person to connect it again;
 * any other error keeps it active for the next try.
 */
export interface ConnectionRefresher {
  readonly apiVersion?: 1;
  refresh(input: {
    readonly connection: Connection;
    readonly signal?: AbortSignal;
  }): AsyncResult<ConnectionRefreshResult>;
}

/** How `refresh` ended. */
export type ConnectionRefreshOutcome =
  | {
      readonly status: "refreshed";
      readonly expiresAt: Temporal.Instant | undefined;
    }
  /** Another worker holds the refresh, or the connection is not active. */
  | { readonly status: "skipped" };

export interface ConnectionsOptions<
  S extends StandardSchemaV1 | undefined = undefined,
> extends BlockTemporalOptions {
  /**
   * A Standard Schema for the connection's extra columns (columns the app's
   * schema files add to the table), keyed by database name.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Connections<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  /** Calls as the user: `rpcTransport(supabase)`. */
  readonly transport: BlockTransport;
  /**
   * Calls as the service role, for connecting, refreshing, sync state and
   * mappings. Default `transport`, for a server that only has the service
   * role.
   */
  readonly service?: BlockTransport;
  /** Default `better_supabase`. */
  readonly schema?: string;
  readonly mappers?: readonly ErrorMapper[];
  /** Revokes a connection's credential when it is disconnected. */
  readonly credentials?: CredentialProvider;
  /** The backoff `failSync` applies. */
  readonly retry?: ConnectionRetry;
  /** Claims `connect({ idempotencyKey })`: `createIdempotency(...)`. */
  readonly idempotency?: IdempotencyClaims | undefined;
}

export interface Connections<F extends object = Record<never, never>> {
  /** Connects an account, or updates the matching one (service role). */
  connect(input: ConnectionInput<F>): AsyncResult<Connection<F>>;
  get(connectionId: string): AsyncResult<Connection<F>>;
  list(organizationId: string): AsyncResult<readonly Connection<F>[]>;
  /**
   * Disconnects an account with its sync state and mappings, then revokes its
   * credential when `credentials` is set. The manage permission disconnects any
   * account of the tenant, a member their own. False when the caller sees no
   * such connection.
   */
  disconnect(connectionId: string): AsyncResult<boolean>;
  /**
   * Refreshes the token under a lease, so one worker refreshes at a time
   * (service role).
   */
  refresh(input: {
    connectionId: string;
    refresher: ConnectionRefresher;
    leaseSeconds?: number;
    signal?: AbortSignal;
  }): AsyncResult<ConnectionRefreshOutcome>;
  /**
   * Active connections whose token expires within `withinSeconds` (service
   * role).
   */
  dueRefreshes(input?: {
    withinSeconds?: number;
    limit?: number;
  }): AsyncResult<readonly Connection<F>[]>;
  /**
   * Claims a run of a resource's sync, creating its state on first use.
   * Undefined when another worker holds it, it is disabled, its backoff has not
   * passed (unless `force`) or the connection is not active (service role).
   */
  claimSync(input: {
    connectionId: string;
    resource: string;
    targetType?: string;
    targetId?: string;
    leaseSeconds?: number;
    force?: boolean;
  }): AsyncResult<ClaimedConnectionSync | undefined>;
  /** Stores the new cursor and clears the failures. False for a lost claim. */
  completeSync(input: {
    sync: ClaimedConnectionSync;
    cursor: string | undefined;
    nextAt?: Temporal.Instant;
  }): AsyncResult<boolean>;
  /**
   * Records a failed run with backoff, disabling the sync after
   * `retry.maxFailures` in a row. `fullResync`: the provider dropped the
   * cursor. Undefined for a lost claim.
   */
  failSync(input: {
    sync: ClaimedConnectionSync;
    error: string;
    fullResync?: boolean;
  }): AsyncResult<
    | {
        readonly failures: number;
        readonly nextAttemptAt: Temporal.Instant;
        readonly disabled: boolean;
      }
    | undefined
  >;
  /** Starts a failing or disabled sync again now (manage permission). */
  resetSync(input: {
    syncId: string;
    fullResync?: boolean;
  }): AsyncResult<boolean>;
  syncs(connectionId: string): AsyncResult<readonly ConnectionSync[]>;
  /** Syncs whose next attempt is due (service role). */
  dueSyncs(input?: {
    limit?: number;
  }): AsyncResult<readonly DueConnectionSync[]>;
  /**
   * Of the items a provider sent, the ones a sync has to apply: new, changed
   * etag, deleted before, or without a local record (service role).
   */
  changedMappings(input: {
    connectionId: string;
    resource: string;
    items: readonly {
      readonly externalId: string;
      readonly etag?: string | null;
    }[];
  }): AsyncResult<readonly PendingConnectionItem[]>;
  /** Records what a sync applied and returns the mappings that changed. */
  upsertMappings(input: {
    connectionId: string;
    resource: string;
    items: readonly ConnectionMappingWrite[];
  }): AsyncResult<readonly ChangedConnectionMapping[]>;
  findMappings(input: {
    connectionId: string;
    resource: string;
    externalIds: readonly string[];
  }): AsyncResult<readonly ConnectionMapping[]>;
  /** Live mappings a full listing did not see since `seenBefore`. */
  staleMappings(input: {
    connectionId: string;
    resource: string;
    seenBefore: Temporal.Instant;
  }): AsyncResult<readonly ConnectionMapping[]>;
}

const STATUSES: readonly ConnectionStatus[] = [
  "active",
  "reauthorize",
  "disabled",
];

const SYNC_STATUSES: readonly ConnectionSyncStatus[] = [
  "idle",
  "failing",
  "disabled",
];

function statusOf<T extends string>(
  value: unknown,
  allowed: readonly T[],
  what: string,
): T {
  const found = allowed.find((status) => status === value);

  if (found === undefined) {
    throw new TypeError(`${what} returned status ${JSON.stringify(value)}`);
  }

  return found;
}

/** A connection row from the module's functions. */
function connectionOf(value: unknown): Connection {
  const row = recordOf(value, "connection");

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    userId: optionalText(row["userId"]),
    provider: textOf(row["provider"]),
    accountId: textOf(row["accountId"]),
    label: optionalText(row["label"]),
    scopes: stringsOf(row["scopes"]),
    status: statusOf(row["status"], STATUSES, "connection"),
    credentialRef: credentialRefOf(row["credentialRef"]),
    tokenExpiresAt: optionalInstant(row["tokenExpiresAt"]),
    lastRefreshedAt: optionalInstant(row["lastRefreshedAt"]),
    lastError: optionalText(row["lastError"]),
    lastErrorAt: optionalInstant(row["lastErrorAt"]),
    metadata: isRecord(row["metadata"]) ? row["metadata"] : {},
    createdAt: instantOf(row["createdAt"]),
    updatedAt: instantOf(row["updatedAt"]),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
  };
}

function syncOf(value: unknown): ConnectionSync {
  const row = recordOf(value, "connection sync");

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    connectionId: textOf(row["connectionId"]),
    resource: textOf(row["resource"]),
    targetType: optionalText(row["targetType"]),
    targetId: optionalText(row["targetId"]),
    cursor: optionalText(row["cursor"]),
    fullResync: row["fullResync"] === true,
    status: statusOf(row["status"], SYNC_STATUSES, "connection sync"),
    lastRunAt: optionalInstant(row["lastRunAt"]),
    lastSuccessAt: optionalInstant(row["lastSuccessAt"]),
    lastError: optionalText(row["lastError"]),
    lastErrorAt: optionalInstant(row["lastErrorAt"]),
    failures: Number(row["failures"] ?? 0),
    nextAttemptAt: instantOf(row["nextAttemptAt"]),
    disabledAt: optionalInstant(row["disabledAt"]),
  };
}

function mappingOf(value: unknown): ConnectionMapping {
  const row = recordOf(value, "connection mapping");

  return {
    externalId: textOf(row["externalId"]),
    subjectType: optionalText(row["subjectType"]),
    subjectId: optionalText(row["subjectId"]),
    etag: optionalText(row["etag"]),
    lastSeenAt: instantOf(row["lastSeenAt"]),
    removedAt: optionalInstant(row["removedAt"]),
  };
}

/** What `fail_connection_sync` returns. */
function failedSyncOf(value: unknown): {
  readonly failures: number;
  readonly nextAttemptAt: Temporal.Instant;
  readonly disabled: boolean;
} {
  const row = recordOf(value, "fail_connection_sync");

  return {
    failures: Number(row["failures"]),
    nextAttemptAt: instantOf(row["nextAttemptAt"]),
    disabled: row["disabled"] === true,
  };
}

/** Whether a refresh error means the grant is gone. */
function needsReauthorize(error: DbError): boolean {
  return (
    error.kind === "unauthorized" || error.hint === "CONNECTION_REAUTHORIZE"
  );
}

/** The credential subject a connection's token belongs to. */
function subjectOf(connection: Connection): CredentialSubject {
  return connection.userId === undefined
    ? { type: "app" }
    : { type: "user", id: connection.userId };
}

/**
 * A `ConnectionRefresher` that refreshes through a `CredentialProvider`: it
 * asks for a fresh token for the connection's `credentialRef` and keeps its
 * expiry. The provider holds the refresh token and rotates it.
 */
export function credentialRefresher(
  provider: CredentialProvider,
): ConnectionRefresher {
  return {
    apiVersion: 1,
    refresh: ({ connection, signal }) => {
      const ref = connection.credentialRef;

      if (ref === undefined) {
        return AsyncResult.err(
          dbError("unauthorized", "The connection holds no credential", {
            hint: "CONNECTION_REAUTHORIZE",
          }),
        );
      }

      return provider
        .getToken(ref, {
          subject: subjectOf(connection),
          scopes: connection.scopes,
          fresh: true,
          ...(signal === undefined ? {} : { signal }),
        })
        .map((token) =>
          token.expiresAt === undefined ? {} : { expiresAt: token.expiresAt },
        );
    },
  };
}

/** The `connections` block's client. */
export function createConnections<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: ConnectionsOptions<S>): Connections<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);

  const fields: BlockFields<F> = blockFields(
    options.fields,
    "connection fields",
  );

  const call = blockCall(options.transport, options.schema, options.mappers);

  const service = blockCall(
    options.service ?? options.transport,
    options.schema,
    options.mappers,
  );

  const retry = options.retry ?? {};

  const get = (connectionId: string): AsyncResult<Connection<F>> =>
    call("get_connection", { connection_id: connectionId }, (value) =>
      value === null || value === undefined ? undefined : connectionOf(value),
    ).andThen((connection) =>
      connection === undefined
        ? AsyncResult.err<Connection<F>>(
            notFoundError("connection not found", "CONNECTION_NOT_FOUND"),
          )
        : fields.row(connection),
    );

  const client: Connections<F> = {
    connect: (input) =>
      fields
        .args(input.fields)
        .andThen((extra) => {
          const sent = {
            tenant: input.organizationId,
            provider: input.provider,
            account_id: input.accountId,
            connection: {
              ...(input.userId === undefined ? {} : { userId: input.userId }),
              ...(input.label === undefined ? {} : { label: input.label }),
              ...(input.scopes === undefined ? {} : { scopes: input.scopes }),
              ...(input.status === undefined ? {} : { status: input.status }),
              ...(input.credentialRef === undefined
                ? {}
                : { credentialRef: input.credentialRef }),
              ...(input.tokenExpiresAt === undefined
                ? {}
                : { tokenExpiresAt: instantArg(input.tokenExpiresAt) }),
              ...(input.metadata === undefined
                ? {}
                : { metadata: input.metadata }),
              ...(input.createdBy === undefined
                ? {}
                : { createdBy: input.createdBy }),
              ...(extra === undefined ? {} : { fields: extra }),
              ...(input.expectedVersion === undefined
                ? {}
                : { expectedVersion: instantArg(input.expectedVersion) }),
            },
          };

          return idempotentCall({
            claims: options.idempotency,
            key: input.idempotencyKey,
            scope: input.organizationId,
            name: "upsert_connection",
            args: sent,
            run: () => service("upsert_connection", sent, (value) => value),
            decode: connectionOf,
          });
        })
        .andThen(fields.row),
    get,
    list: (organizationId) =>
      call("list_connections", { tenant: organizationId }, (value) =>
        recordsOf(value, "list_connections").map(connectionOf),
      ).andThen(fields.rows),
    disconnect: (connectionId) =>
      call("delete_connection", { connection_id: connectionId }, (value) =>
        value === null || value === undefined ? undefined : connectionOf(value),
      ).andThen((connection) => {
        if (connection === undefined) {
          return AsyncResult.ok(false);
        }

        const ref = connection.credentialRef;

        return ref === undefined
          ? AsyncResult.ok(true)
          : revokeIfConfigured(options.credentials, ref, {
              subject: subjectOf(connection),
              tenant: connection.organizationId,
            }).map(() => true);
      }),
    refresh: ({ connectionId, refresher, leaseSeconds, signal }) => {
      const checked = injectableOf("connections refresher", refresher);

      return service(
        "claim_connection_refresh",
        { connection_id: connectionId, lease_seconds: leaseSeconds ?? 60 },
        (value): ClaimedConnectionRefresh | undefined =>
          value === null || value === undefined
            ? undefined
            : {
                ...connectionOf(value),
                claim: textOf(recordOf(value, "claim")["claim"]),
              },
      ).andThen((claimed) => {
        if (claimed === undefined) {
          return AsyncResult.ok<ConnectionRefreshOutcome>({
            status: "skipped",
          });
        }

        return AsyncResult.from(async () => {
          const refreshed = await checked.refresh({
            connection: claimed,
            ...(signal === undefined ? {} : { signal }),
          });

          if (!refreshed.ok) {
            const failed = await service(
              "fail_connection_refresh",
              {
                connection_id: claimed.id,
                claim: claimed.claim,
                error: refreshed.error.message,
                reauthorize: needsReauthorize(refreshed.error),
              },
              () => undefined,
            );

            return failed.ok ? refreshed : failed;
          }

          const expiresAt = refreshed.data.expiresAt;

          return service(
            "complete_connection_refresh",
            {
              connection_id: claimed.id,
              claim: claimed.claim,
              expires_at: instantArg(expiresAt) ?? null,
              credential_ref: refreshed.data.credentialRef ?? null,
            },
            (done): ConnectionRefreshOutcome =>
              done === true
                ? { status: "refreshed", expiresAt }
                : { status: "skipped" },
          );
        });
      });
    },
    dueRefreshes: (input = {}) =>
      service(
        "due_connection_refreshes",
        {
          within_seconds: input.withinSeconds ?? 300,
          max_rows: input.limit ?? 100,
        },
        (value) =>
          recordsOf(value, "due_connection_refreshes").map(connectionOf),
      ).andThen(fields.rows),
    claimSync: (input) =>
      service(
        "claim_connection_sync",
        {
          connection_id: input.connectionId,
          resource: input.resource,
          target_type: input.targetType ?? null,
          target_id: input.targetId ?? null,
          lease_seconds: input.leaseSeconds ?? 300,
          force: input.force ?? false,
        },
        (value) =>
          value === null || value === undefined
            ? undefined
            : {
                ...syncOf(value),
                claim: textOf(recordOf(value, "claim")["claim"]),
              },
      ),
    completeSync: ({ sync, cursor, nextAt }) =>
      service(
        "complete_connection_sync",
        {
          sync_id: sync.id,
          claim: sync.claim,
          cursor: cursor ?? null,
          next_at: instantArg(nextAt) ?? null,
        },
        (value) => value === true,
      ),
    failSync: ({ sync, error, fullResync }) =>
      service(
        "fail_connection_sync",
        {
          sync_id: sync.id,
          claim: sync.claim,
          error,
          full_resync: fullResync ?? false,
          max_failures: retry.maxFailures ?? 8,
          base_seconds: retry.baseDelaySeconds ?? 60,
          max_seconds: retry.maxDelaySeconds ?? 21_600,
        },
        (value) =>
          value === null || value === undefined
            ? undefined
            : failedSyncOf(value),
      ),
    resetSync: ({ syncId, fullResync }) =>
      call(
        "reset_connection_sync",
        { sync_id: syncId, full_resync: fullResync ?? false },
        (value) => value === true,
      ),
    syncs: (connectionId) =>
      call("list_connection_syncs", { connection_id: connectionId }, (value) =>
        recordsOf(value, "list_connection_syncs").map(syncOf),
      ),
    dueSyncs: (input = {}) =>
      service(
        "due_connection_syncs",
        { max_rows: input.limit ?? 100 },
        (value) =>
          recordsOf(value, "due_connection_syncs").map((row) => ({
            ...syncOf(row),
            provider: textOf(row["provider"]),
          })),
      ),
    changedMappings: ({ connectionId, resource, items }) =>
      service(
        "changed_connection_mappings",
        {
          connection_id: connectionId,
          resource,
          items: items.map((item) => ({
            externalId: item.externalId,
            etag: item.etag ?? null,
          })),
        },
        (value) =>
          recordsOf(value, "changed_connection_mappings").map((row) => ({
            externalId: textOf(row["externalId"]),
            subjectType: optionalText(row["subjectType"]),
            subjectId: optionalText(row["subjectId"]),
            deleted: optionalText(row["removedAt"]) !== undefined,
          })),
      ),
    upsertMappings: ({ connectionId, resource, items }) =>
      service(
        "upsert_connection_mappings",
        {
          connection_id: connectionId,
          resource,
          items: items.map((item) => ({
            externalId: item.externalId,
            etag: item.etag ?? null,
            ...(item.subjectType === undefined
              ? {}
              : { subjectType: item.subjectType }),
            ...(item.subjectId === undefined
              ? {}
              : { subjectId: item.subjectId }),
            deleted: item.deleted ?? false,
          })),
        },
        (value) =>
          recordsOf(value, "upsert_connection_mappings").map((row) => ({
            ...mappingOf(row),
            created: row["created"] === true,
            deleted: row["deleted"] === true,
          })),
      ),
    findMappings: ({ connectionId, resource, externalIds }) =>
      service(
        "find_connection_mappings",
        { connection_id: connectionId, resource, external_ids: externalIds },
        (value) => recordsOf(value, "find_connection_mappings").map(mappingOf),
      ),
    staleMappings: ({ connectionId, resource, seenBefore }) =>
      service(
        "stale_connection_mappings",
        {
          connection_id: connectionId,
          resource,
          seen_before: seenBefore.toString(),
        },
        (value) => recordsOf(value, "stale_connection_mappings").map(mappingOf),
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "connections",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
