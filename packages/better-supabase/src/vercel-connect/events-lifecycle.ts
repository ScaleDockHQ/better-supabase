import type { DbError } from "../core/errors.ts";
import type { CredentialSubject } from "../credentials/provider.ts";
import type {
  ConnectEventStatus,
  ConnectEventSubscription,
  ConnectEventSubscriptions,
} from "./events.ts";

import { errorText, isRecord } from "../core/block-helpers.ts";
import { dbError } from "../core/errors.ts";
import { importOptionalPeer } from "../core/optional-peer.ts";
import { AsyncResult, err, ok } from "../core/result.ts";
import { temporal } from "../core/temporal-required.ts";
import { connectSubject } from "./vercel-connect.ts";

/** An event descriptor returned by `@vercel/connect/mcp` catalog discovery. */
export interface ConnectEventDescriptor {
  readonly name: string;
  readonly description?: string;
  readonly delivery: readonly ("webhook" | "poll" | "push")[];
  readonly inputSchema: Readonly<Record<string, unknown>>;
  readonly payloadSchema: Readonly<Record<string, unknown>>;
}

/** Subscription shape returned by `@vercel/connect/mcp`. */
export interface ConnectMcpSubscription {
  readonly id: string;
  readonly connectorId: string;
  readonly projectId: string;
  readonly environment: string;
  readonly subject: CredentialSubject;
  readonly name: string;
  readonly arguments: Readonly<Record<string, unknown>>;
  readonly destination: { readonly path: string };
  readonly context: Readonly<Record<string, unknown>>;
  readonly status: ConnectEventStatus;
  readonly expiresAt: string | null;
  readonly createdAt: string;
  readonly updatedAt: string;
  readonly cleanupStatus?: "pending" | "complete" | "exhausted";
  readonly stopReason?: string;
  readonly lastError?: string;
}

/** Upstream token selection passed to `@vercel/connect/mcp` event calls. */
export interface ConnectEventTokenParams {
  readonly subject: CredentialSubject;
  readonly scopes?: readonly string[];
  readonly installationId?: string;
}

/** Request options forwarded to `@vercel/connect/mcp` event calls. */
export interface ConnectEventMcpRequestOptions {
  readonly vercelToken?: string;
  readonly getAuthHeaders?: () =>
    | Record<string, string>
    | Promise<Record<string, string>>;
  readonly region?: string;
  readonly teamId?: string;
  readonly orgId?: string;
}

/**
 * The `@vercel/connect/mcp` event lifecycle functions, typed structurally so
 * `@vercel/connect` stays an optional peer.
 */
export interface ConnectEventMcpModule {
  experimental_discoverEvents?(
    connector: string,
    params: {
      readonly tokenParams: ConnectEventTokenParams;
      readonly mcpUrl?: string;
    },
    options?: ConnectEventMcpRequestOptions,
  ): Promise<{
    readonly status: "supported" | "unsupported" | "unavailable" | "needs_auth";
  }>;
  experimental_listEventTypes?(
    connector: string,
    params: {
      readonly tokenParams: ConnectEventTokenParams;
      readonly mcpUrl?: string;
      readonly cursor?: string;
    },
    options?: ConnectEventMcpRequestOptions,
  ): Promise<{
    readonly events: readonly ConnectEventDescriptor[];
    readonly nextCursor?: string;
  }>;
  experimental_subscribe(
    connector: string,
    params: {
      readonly tokenParams: ConnectEventTokenParams;
      readonly mcpUrl?: string;
      readonly name: string;
      readonly arguments: Readonly<Record<string, unknown>>;
      readonly destination: { readonly path: string };
      readonly context?: Readonly<Record<string, unknown>>;
      readonly idempotencyKey: string;
      readonly ttlMs: number | null;
    },
    options?: ConnectEventMcpRequestOptions,
  ): Promise<ConnectMcpSubscription>;
  experimental_listSubscriptions(
    connector: string,
    params: {
      readonly tokenParams: ConnectEventTokenParams;
      readonly cursor?: string;
      readonly status?: ConnectEventStatus;
      readonly limit?: number;
    },
    options?: ConnectEventMcpRequestOptions,
  ): Promise<{
    readonly subscriptions: readonly ConnectMcpSubscription[];
    readonly pagination: { readonly next: string | null };
  }>;
  experimental_unsubscribe(
    connector: string,
    params: {
      readonly id: string;
      readonly expectedSubject?: CredentialSubject;
    },
    options?: ConnectEventMcpRequestOptions,
  ): Promise<ConnectMcpSubscription>;
}

/** Generic authorization check run before every Connect event operation. */
export interface ConnectEventAuthorizationInput {
  readonly action:
    | "discover"
    | "subscribe"
    | "list"
    | "reconcile"
    | "unsubscribe";
  readonly tenantId: string;
  readonly connectorId?: string;
  readonly userId?: string;
  readonly subscriptionId?: string;
  readonly eventName?: string;
}

/** Pluggable authorization hook; returning `false` or throwing denies the call. */
export interface ConnectEventAuthorizer {
  authorize(input: ConnectEventAuthorizationInput): boolean | Promise<boolean>;
}

export interface ConnectEventsOptions {
  /** Per-tenant subscription store, such as `postgresConnectEventSubscriptions`. */
  readonly subscriptions: ConnectEventSubscriptions;
  /**
   * Destination path registered on new subscriptions, e.g.
   * `/api/connect/events`.
   */
  readonly path: string;
  /**
   * Project Supabase URL; derives the Connect user subject issuer via
   * `connectSubject` when callers pass `userId` without an explicit `subject`.
   */
  readonly supabaseUrl?: string;
  /**
   * Opt-in upstream event catalog discovery. Defaults to `false`, so `discover`
   * refuses to contact upstream MCP servers unless explicitly enabled.
   */
  readonly discovery?: boolean;
  /** Generic authorization hook checked before every lifecycle call. */
  readonly authorization?: ConnectEventAuthorizer;
  /** Options forwarded to `@vercel/connect/mcp` calls. */
  readonly requestOptions?: ConnectEventMcpRequestOptions;
  /** Loads `@vercel/connect/mcp`; defaults to importing the optional peer. */
  readonly loadMcp?: () => Promise<unknown>;
}

export interface ConnectEventScopeInput {
  readonly tenantId: string;
  readonly connectorId: string;
  readonly userId?: string;
  readonly subject?: CredentialSubject;
  readonly scopes?: readonly string[];
  readonly installationId?: string;
  readonly mcpUrl?: string;
}

export interface ConnectEventDiscoverInput extends ConnectEventScopeInput {
  /** Set to `false` to check support without fetching the event catalog. */
  readonly listEventTypes?: boolean;
  readonly cursor?: string;
}

export interface ConnectEventDiscoverResult {
  readonly status: "supported" | "unsupported" | "unavailable" | "needs_auth";
  readonly events: readonly ConnectEventDescriptor[];
  readonly nextCursor?: string;
}

export interface ConnectEventSubscribeInput extends ConnectEventScopeInput {
  readonly name: string;
  readonly arguments?: Readonly<Record<string, unknown>>;
  readonly context?: Readonly<Record<string, unknown>>;
  readonly idempotencyKey: string;
  /** Lifetime in milliseconds, or `null` for an indefinite watch. */
  readonly ttlMs: number | null;
}

export interface ConnectEventListInput {
  readonly tenantId: string;
  readonly connectorId?: string;
  readonly userId?: string;
  readonly status?: ConnectEventStatus;
}

export interface ConnectEventReconcileInput extends ConnectEventScopeInput {
  readonly limit?: number;
}

export interface ConnectEventReconcileError {
  readonly id: string;
  readonly operation: "adopt" | "update" | "stop";
  readonly error: DbError;
}

export interface ConnectEventReconcileResult {
  readonly adopted: readonly ConnectEventSubscription[];
  readonly updated: readonly ConnectEventSubscription[];
  readonly stopped: readonly string[];
  readonly unchanged: readonly string[];
  readonly failures: readonly ConnectEventReconcileError[];
}

export interface ConnectEventUnsubscribeInput {
  readonly tenantId: string;
  readonly connectorId: string;
  readonly id: string;
  readonly userId?: string;
  readonly subject?: CredentialSubject;
  /** Removes the local row instead of marking it `stopped`. Default: `false`. */
  readonly remove?: boolean;
}

/**
 * Managed Connect event subscription lifecycle over `@vercel/connect/mcp` and
 * the store.
 */
export interface ConnectEvents {
  discover(
    input: ConnectEventDiscoverInput,
  ): AsyncResult<ConnectEventDiscoverResult>;
  subscribe(
    input: ConnectEventSubscribeInput,
  ): AsyncResult<ConnectEventSubscription>;
  list(
    input: ConnectEventListInput,
  ): AsyncResult<readonly ConnectEventSubscription[]>;
  reconcile(
    input: ConnectEventReconcileInput,
  ): AsyncResult<ConnectEventReconcileResult>;
  unsubscribe(
    input: ConnectEventUnsubscribeInput,
  ): AsyncResult<ConnectEventSubscription | null>;
}

const isConnectEventMcp = (value: unknown): value is ConnectEventMcpModule =>
  isRecord(value) &&
  typeof value["experimental_subscribe"] === "function" &&
  typeof value["experimental_listSubscriptions"] === "function" &&
  typeof value["experimental_unsubscribe"] === "function";

const defaultLoadMcp = (): Promise<unknown> =>
  importOptionalPeer("@vercel/connect/mcp");

const REMOTE_LIVE: ReadonlySet<ConnectEventStatus> = new Set([
  "pending",
  "active",
  "needs_auth",
]);

const instantOf = (value: unknown): Temporal.Instant | undefined => {
  if (value instanceof Date) {
    return temporal().Instant.fromEpochMilliseconds(value.getTime());
  }

  return typeof value === "string"
    ? temporal().Instant.from(new Date(value).toISOString())
    : undefined;
};

function isUpstreamNotFound(cause: unknown): boolean {
  if (!isRecord(cause)) {
    return false;
  }

  const status = cause["status"] ?? cause["statusCode"];

  if (status === 404) {
    return true;
  }

  const code = cause["code"];

  return code === "not_found" || code === "subscription_not_found";
}

function upstreamError(cause: unknown, action: string): DbError {
  if (cause instanceof TypeError) {
    return dbError("invalid_request", cause.message, {
      hint: "CONNECT_EVENTS_INVALID_REQUEST",
    });
  }

  if (isUpstreamNotFound(cause)) {
    return dbError("not_found", errorText(cause), {
      hint: "CONNECT_EVENTS_NOT_FOUND",
    });
  }

  if (
    cause instanceof Error &&
    (cause.name === "ConsentRequiredError" ||
      cause.name === "UserAuthorizationRequiredError" ||
      cause.name === "ConnectorInstallationRequiredError" ||
      cause.name === "NoValidTokenError")
  ) {
    return dbError("forbidden", cause.message, {
      hint: "CONNECT_EVENTS_AUTH_REQUIRED",
    });
  }

  return dbError(
    "network",
    `Connect event ${action} failed: ${errorText(cause)}`,
    { hint: "CONNECT_EVENTS_UPSTREAM_FAILED" },
  );
}

function resolveSubject(
  input: { readonly userId?: string; readonly subject?: CredentialSubject },
  supabaseUrl: string | undefined,
): CredentialSubject {
  if (input.subject !== undefined) {
    return input.subject;
  }

  if (input.userId !== undefined) {
    return supabaseUrl === undefined
      ? { type: "user", id: input.userId }
      : connectSubject({ id: input.userId }, { supabaseUrl });
  }

  return { type: "app" };
}

function tokenParamsOf(
  input: ConnectEventScopeInput,
  supabaseUrl: string | undefined,
): ConnectEventTokenParams {
  return {
    subject: resolveSubject(input, supabaseUrl),
    ...(input.scopes === undefined ? {} : { scopes: input.scopes }),
    ...(input.installationId === undefined
      ? {}
      : { installationId: input.installationId }),
  };
}

function subscriptionFromMcp(
  remote: ConnectMcpSubscription,
  tenantId: string,
  fallbackUserId: string | undefined,
): ConnectEventSubscription {
  const userId =
    remote.subject.type === "user" ? remote.subject.id : fallbackUserId;

  const reason = remote.lastError ?? remote.stopReason;

  const expiresAt =
    remote.expiresAt === null ? undefined : instantOf(remote.expiresAt);

  const createdAt = instantOf(remote.createdAt);

  return {
    id: remote.id,
    tenantId,
    connectorId: remote.connectorId,
    ...(userId === undefined ? {} : { userId }),
    name: remote.name,
    status: remote.status,
    ...(reason === undefined ? {} : { statusReason: reason }),
    ...(expiresAt === undefined ? {} : { expiresAt }),
    ...(createdAt === undefined ? {} : { createdAt }),
  };
}

function subscriptionsDiffer(
  local: ConnectEventSubscription,
  next: ConnectEventSubscription,
): boolean {
  return (
    local.status !== next.status ||
    local.statusReason !== next.statusReason ||
    local.name !== next.name ||
    local.userId !== next.userId ||
    local.expiresAt?.epochMilliseconds !== next.expiresAt?.epochMilliseconds
  );
}

/**
 * Manages Connect MCP event subscriptions across `@vercel/connect/mcp` and the
 * per-tenant subscription store (`postgresConnectEventSubscriptions`).
 *
 * Discovery is opt-in (`discovery: true`). Every operation checks the optional
 * generic `authorization` hook before calling upstream or reading the store,
 * and `subscribe`, `reconcile` and `unsubscribe` recover from partial
 * failures.
 */
export function connectEvents(options: ConnectEventsOptions): ConnectEvents {
  const load = async (): Promise<
    | { readonly ok: true; readonly module: ConnectEventMcpModule }
    | { readonly ok: false; readonly error: DbError }
  > => {
    const loaded = await (options.loadMcp ?? defaultLoadMcp)();

    if (!isConnectEventMcp(loaded)) {
      return {
        ok: false,
        error: dbError(
          "unexpected",
          "Connect events need the @vercel/connect package: pnpm add @vercel/connect",
          { hint: "CONNECT_EVENTS_MISSING_PEER" },
        ),
      };
    }

    return { ok: true, module: loaded };
  };

  const authorize = async (
    input: ConnectEventAuthorizationInput,
  ): Promise<DbError | undefined> => {
    if (options.authorization === undefined) {
      return undefined;
    }

    try {
      const allowed = await options.authorization.authorize(input);

      if (!allowed) {
        return dbError(
          "forbidden",
          `Not authorized to ${input.action} Connect events.`,
          { hint: "CONNECT_EVENTS_FORBIDDEN" },
        );
      }

      return undefined;
    } catch (cause) {
      return dbError(
        "forbidden",
        `Authorization check failed for ${input.action}: ${errorText(cause)}`,
        { hint: "CONNECT_EVENTS_FORBIDDEN" },
      );
    }
  };

  return {
    discover(input) {
      return AsyncResult.from<ConnectEventDiscoverResult>(async () => {
        if (options.discovery !== true) {
          return err(
            dbError(
              "forbidden",
              "Connect event discovery is disabled; enable discovery: true to query upstream event catalogs.",
              { hint: "CONNECT_EVENTS_DISCOVERY_DISABLED" },
            ),
          );
        }

        const denied = await authorize({
          action: "discover",
          tenantId: input.tenantId,
          connectorId: input.connectorId,
          ...(input.userId === undefined ? {} : { userId: input.userId }),
        });

        if (denied !== undefined) {
          return err(denied);
        }

        const mcp = await load();

        if (!mcp.ok) {
          return err(mcp.error);
        }

        if (mcp.module.experimental_discoverEvents === undefined) {
          return err(
            dbError(
              "unexpected",
              "@vercel/connect/mcp does not expose experimental_discoverEvents.",
              { hint: "CONNECT_EVENTS_UNSUPPORTED" },
            ),
          );
        }

        const source = {
          tokenParams: tokenParamsOf(input, options.supabaseUrl),
          ...(input.mcpUrl === undefined ? {} : { mcpUrl: input.mcpUrl }),
        };

        try {
          const probe = await mcp.module.experimental_discoverEvents(
            input.connectorId,
            source,
            options.requestOptions,
          );

          if (
            probe.status !== "supported" ||
            input.listEventTypes === false ||
            mcp.module.experimental_listEventTypes === undefined
          ) {
            return ok({ status: probe.status, events: [] });
          }

          const catalog = await mcp.module.experimental_listEventTypes(
            input.connectorId,
            {
              ...source,
              ...(input.cursor === undefined ? {} : { cursor: input.cursor }),
            },
            options.requestOptions,
          );

          return ok({
            status: probe.status,
            events: catalog.events,
            ...(catalog.nextCursor === undefined
              ? {}
              : { nextCursor: catalog.nextCursor }),
          });
        } catch (cause) {
          return err(upstreamError(cause, "discover"));
        }
      });
    },

    subscribe(input) {
      return AsyncResult.from(async () => {
        const denied = await authorize({
          action: "subscribe",
          tenantId: input.tenantId,
          connectorId: input.connectorId,
          ...(input.userId === undefined ? {} : { userId: input.userId }),
          eventName: input.name,
        });

        if (denied !== undefined) {
          return err(denied);
        }

        const mcp = await load();

        if (!mcp.ok) {
          return err(mcp.error);
        }

        const tokenParams = tokenParamsOf(input, options.supabaseUrl);
        let created: ConnectMcpSubscription;

        try {
          created = await mcp.module.experimental_subscribe(
            input.connectorId,
            {
              tokenParams,
              ...(input.mcpUrl === undefined ? {} : { mcpUrl: input.mcpUrl }),
              name: input.name,
              arguments: input.arguments ?? {},
              destination: { path: options.path },
              context: { ...input.context, tenantId: input.tenantId },
              idempotencyKey: input.idempotencyKey,
              ttlMs: input.ttlMs,
            },
            options.requestOptions,
          );
        } catch (cause) {
          return err(upstreamError(cause, "subscribe"));
        }

        const record = subscriptionFromMcp(
          created,
          input.tenantId,
          input.userId,
        );

        const saved = await options.subscriptions.save(record);

        if (saved.ok) {
          return ok(record);
        }

        // Partial failure recovery: roll back the newly created upstream watch
        // when persisting to the local store fails.
        let rolledBack = false;

        try {
          await mcp.module.experimental_unsubscribe(
            input.connectorId,
            { id: created.id, expectedSubject: tokenParams.subject },
            options.requestOptions,
          );
          rolledBack = true;
        } catch {
          rolledBack = false;
        }

        return err(
          dbError(saved.error.kind, saved.error.message, {
            hint: rolledBack
              ? "CONNECT_EVENTS_STORE_FAILED_ROLLED_BACK"
              : "CONNECT_EVENTS_STORE_FAILED_ROLLBACK_INCOMPLETE",
            details: rolledBack
              ? `Rolled back upstream subscription ${created.id}.`
              : `Failed to roll back upstream subscription ${created.id}; run reconcile to converge.`,
          }),
        );
      });
    },

    list(input) {
      return AsyncResult.from(async () => {
        const denied = await authorize({
          action: "list",
          tenantId: input.tenantId,
          ...(input.connectorId === undefined
            ? {}
            : { connectorId: input.connectorId }),
          ...(input.userId === undefined ? {} : { userId: input.userId }),
        });

        if (denied !== undefined) {
          return err(denied);
        }

        const listed = await options.subscriptions.listByTenant(
          input.tenantId,
          input.status === undefined ? undefined : { status: input.status },
        );

        if (!listed.ok) {
          return listed;
        }

        return ok(
          listed.data.filter(
            (item) =>
              (input.connectorId === undefined ||
                item.connectorId === input.connectorId) &&
              (input.userId === undefined || item.userId === input.userId),
          ),
        );
      });
    },

    reconcile(input) {
      return AsyncResult.from(async () => {
        const denied = await authorize({
          action: "reconcile",
          tenantId: input.tenantId,
          connectorId: input.connectorId,
          ...(input.userId === undefined ? {} : { userId: input.userId }),
        });

        if (denied !== undefined) {
          return err(denied);
        }

        const mcp = await load();

        if (!mcp.ok) {
          return err(mcp.error);
        }

        const tokenParams = tokenParamsOf(input, options.supabaseUrl);
        const remotes: ConnectMcpSubscription[] = [];
        let cursor: string | undefined;

        try {
          do {
            const page = await mcp.module.experimental_listSubscriptions(
              input.connectorId,
              {
                tokenParams,
                ...(cursor === undefined ? {} : { cursor }),
                ...(input.limit === undefined ? {} : { limit: input.limit }),
              },
              options.requestOptions,
            );

            remotes.push(...page.subscriptions);
            cursor = page.pagination.next ?? undefined;
          } while (cursor !== undefined);
        } catch (cause) {
          return err(upstreamError(cause, "reconcile"));
        }

        const localResult = await options.subscriptions.listByTenant(
          input.tenantId,
        );

        if (!localResult.ok) {
          return localResult;
        }

        const locals = localResult.data.filter(
          (item) =>
            item.connectorId === input.connectorId &&
            (input.userId === undefined || item.userId === input.userId),
        );

        const localById = new Map(locals.map((item) => [item.id, item]));
        const seenRemoteIds = new Set<string>();

        const adopted: ConnectEventSubscription[] = [];
        const updated: ConnectEventSubscription[] = [];
        const stopped: string[] = [];
        const unchanged: string[] = [];
        const failures: ConnectEventReconcileError[] = [];

        for (const remote of remotes) {
          const contextTenant = remote.context["tenantId"];

          if (
            typeof contextTenant === "string" &&
            contextTenant !== input.tenantId
          ) {
            continue;
          }

          seenRemoteIds.add(remote.id);

          const next = subscriptionFromMcp(
            remote,
            input.tenantId,
            input.userId,
          );

          const existing = localById.get(remote.id);

          if (existing === undefined) {
            const saved = await options.subscriptions.save(next);

            if (saved.ok) {
              adopted.push(next);
            } else {
              failures.push({
                id: remote.id,
                operation: "adopt",
                error: saved.error,
              });
            }
          } else if (subscriptionsDiffer(existing, next)) {
            const saved = await options.subscriptions.save(next);

            if (saved.ok) {
              updated.push(next);
            } else {
              failures.push({
                id: remote.id,
                operation: "update",
                error: saved.error,
              });
            }
          } else {
            unchanged.push(remote.id);
          }
        }

        for (const local of locals) {
          if (seenRemoteIds.has(local.id) || !REMOTE_LIVE.has(local.status)) {
            continue;
          }

          const marked = await options.subscriptions.setStatus(
            local.id,
            "stopped",
            "Missing from upstream Connect subscriptions",
          );

          if (marked.ok) {
            stopped.push(local.id);
          } else {
            failures.push({
              id: local.id,
              operation: "stop",
              error: marked.error,
            });
          }
        }

        return ok({ adopted, updated, stopped, unchanged, failures });
      });
    },

    unsubscribe(input) {
      return AsyncResult.from(async () => {
        const denied = await authorize({
          action: "unsubscribe",
          tenantId: input.tenantId,
          connectorId: input.connectorId,
          ...(input.userId === undefined ? {} : { userId: input.userId }),
          subscriptionId: input.id,
        });

        if (denied !== undefined) {
          return err(denied);
        }

        const existing = await options.subscriptions.get(input.id);

        if (!existing.ok) {
          return existing;
        }

        if (
          existing.data !== null &&
          existing.data.tenantId !== input.tenantId
        ) {
          return err(
            dbError("forbidden", "Subscription belongs to another tenant.", {
              hint: "CONNECT_EVENTS_FORBIDDEN",
            }),
          );
        }

        const mcp = await load();

        if (!mcp.ok) {
          return err(mcp.error);
        }

        const expectedSubject = resolveSubject(
          {
            ...(input.subject === undefined ? {} : { subject: input.subject }),
            ...(input.userId === undefined
              ? existing.data?.userId === undefined
                ? {}
                : { userId: existing.data.userId }
              : { userId: input.userId }),
          },
          options.supabaseUrl,
        );

        let remote: ConnectMcpSubscription | undefined;

        try {
          remote = await mcp.module.experimental_unsubscribe(
            input.connectorId,
            { id: input.id, expectedSubject },
            options.requestOptions,
          );
        } catch (cause) {
          // Partial failure recovery: if upstream already removed the watch,
          // still converge local state instead of leaving an orphaned active row.
          if (!isUpstreamNotFound(cause)) {
            return err(upstreamError(cause, "unsubscribe"));
          }
        }

        if (input.remove === true) {
          const removed = await options.subscriptions.remove(input.id);

          if (!removed.ok) {
            return removed;
          }

          return ok(
            remote === undefined
              ? existing.data
              : subscriptionFromMcp(remote, input.tenantId, input.userId),
          );
        }

        const stopReason =
          remote?.stopReason ??
          (remote === undefined
            ? "Already absent from upstream Connect subscriptions"
            : undefined);

        const marked = await options.subscriptions.setStatus(
          input.id,
          "stopped",
          stopReason,
        );

        if (!marked.ok) {
          return marked;
        }

        if (remote !== undefined) {
          return ok(subscriptionFromMcp(remote, input.tenantId, input.userId));
        }

        return ok(
          existing.data === null
            ? null
            : {
                ...existing.data,
                status: "stopped",
                ...(stopReason === undefined
                  ? {}
                  : { statusReason: stopReason }),
              },
        );
      });
    },
  };
}
