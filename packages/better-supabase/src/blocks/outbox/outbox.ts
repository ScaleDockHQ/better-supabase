import type { BlockOptions, Budget } from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type {
  AuthorizationHooks,
  SubscriberPolicy,
} from "../../core/contracts/authorization-hooks.ts";
import type { DbError } from "../../core/errors.ts";
import type { Kick } from "../../core/kick.ts";
import type { Logger } from "../../core/logger.ts";
import type { BlockProblemOptions } from "../../core/problem.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { CloudEvent, EventSink } from "../../events/index.ts";
import type { CursorPageOptions } from "../shared.ts";

import { blockCall, budget } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { cronRoute } from "../../core/cron-route.ts";
import { DbException } from "../../core/db-exception.ts";
import { kicker, kickHooks } from "../../core/kick.ts";
import { consoleLogger } from "../../core/logger.ts";
import { toDbError } from "../../core/result.ts";
import { DEFAULT_TYPE_PREFIX } from "../../events/cloud-event.ts";
import {
  asDbError,
  run,
  toInstant,
  workerId,
  applyTemporal,
  pageOf,
} from "../shared.ts";

// ---------------------------------------------------------------------------
// Outbox (SQL module `outbox`)

/** One row of the outbox, as `outbox_claim` and `outbox_history` return it. */
export interface OutboxEvent {
  /** The cursor value: increases with every event. */
  readonly position: number;
  readonly id: string;
  readonly type: string;
  readonly payload: unknown;
  /**
   * The module or function that wrote it, e.g.
   * `better-supabase/blocks/organizations`.
   */
  readonly source: string | null;
  readonly subject: string | null;
  readonly tenant: string | null;
  readonly key: string | null;
  readonly actorId: string | null;
  readonly createdAt: Temporal.Instant;
  /** The W3C `traceparent` of the request that emitted it, when there was one. */
  readonly traceparent?: string;
  /** The W3C `tracestate` that came with `traceparent`. */
  readonly tracestate?: string;
  /**
   * The version of the event's schema. 1 unless the writer named one, and for
   * an event stored before versions were.
   */
  readonly schemaVersion: number;
  /** The id of the event that caused this one; absent when none did. */
  readonly causationId?: string;
  /**
   * The id every event of one chain shares: the id of the event that started
   * it, or the one its writer named.
   */
  readonly correlationId: string;
}

export interface EmitOptions {
  readonly subject?: string;
  readonly tenant?: string;
  /** With a key, emitting again (per tenant) returns the first event. */
  readonly key?: string;
  readonly source?: string;
  /**
   * The W3C Trace Context to store with the event. Default: the request's
   * `traceparent` and `tracestate` headers, which PostgREST passes to the
   * database. A malformed `traceparent` is dropped.
   */
  readonly traceparent?: string;
  readonly tracestate?: string;
  /** The version of the event's schema. Default: 1. */
  readonly schemaVersion?: number;
  /** The id of the event that caused this one. Default: the transport's cause. */
  readonly causationId?: string;
  /**
   * The id of the chain the event belongs to. Default: its cause's chain, and
   * without a cause the event starts its own.
   */
  readonly correlationId?: string;
}

/** Names the schema of an outbox event, or none with `undefined`. */
export type OutboxDataschema = (
  event: Pick<OutboxEvent, "type" | "schemaVersion" | "source">,
) => string | undefined;

/**
 * `transport` writes (`emit`) and reads (`history`); `service`, which defaults
 * to `transport`, runs the consumer calls (`register`, `relay`, `consume`,
 * `deadLetters`, `purge`), which need the service role.
 */
export interface OutboxOptions extends BlockOptions {
  /** CloudEvents `source` of the relayed events, e.g. `https://crm.example.com`. */
  readonly source: string;
  /**
   * Prepended to each type with a dot when relaying, e.g. `com.example`.
   * Defaults to `dev.better-supabase`.
   */
  readonly typePrefix?: string;
  /**
   * The CloudEvents `dataschema` of a relayed event, such as
   * `eventDataschema()` from `better-supabase/events` for the published schemas
   * of the blocks' own events. Default: none.
   */
  readonly dataschema?: OutboxDataschema;
  /**
   * Decides, per event, whether a consumer gets it. The consumer is the
   * subscriber `{ principal: <consumer name>, kind: "service" }`. An event it
   * leaves out is skipped and the cursor moves past it; a throw counts as a
   * failed attempt. Defaults to `authorization.delivery.subscribers`.
   */
  readonly subscribers?: SubscriberPolicy;
  /** `server.authorization`, for its `delivery.subscribers` policy. */
  readonly authorization?: Pick<AuthorizationHooks, "delivery">;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: BlockHooks<Outbox>;
  /**
   * Relays right after a successful `emit`, e.g. `{ waitUntil: bsb.waitUntil,
   * run: () => outbox.relay(...) }`.
   */
  readonly kick?: Kick<"outbox">;
  /** Receives the errors `after` hooks and `kick` throw. Default: `console`. */
  readonly logger?: Logger;
}

export interface RegisterOptions {
  /**
   * Type patterns such as `organization.*`, `invoice.paid` or
   * `*.status_changed`. Defaults to every event.
   */
  readonly types?: readonly string[];
  /** Start at the first kept event instead of after the latest one. */
  readonly fromStart?: boolean;
}

export interface RelayOptions {
  /** Events per claim and per `sink.send`. Defaults to 100. */
  readonly batch?: number;
  /** How long a claim holds the consumer. Defaults to `1 minute`. */
  readonly lease?: string;
  /** Stops claiming after this many milliseconds. */
  readonly budgetMs?: number;
  /** Identifies this worker in the lease. Defaults to a random id. */
  readonly owner?: string;
  /**
   * Failures in a row before the event that keeps failing goes to the dead
   * letters and the cursor moves past it. Defaults to 10.
   */
  readonly maxAttempts?: number;
  /** The longest wait between failed attempts. Defaults to `10 minutes`. */
  readonly maxBackoff?: string;
}

export interface RelayResult {
  /** Events handed to the sink or handler. */
  readonly delivered: number;
  /**
   * Events the `subscribers` policy kept from the consumer, when there were
   * any.
   */
  readonly refused?: number;
  /**
   * Set when the sink threw: the consumer backs off and retries the batch one
   * event at a time.
   */
  readonly error?: DbError;
  /** 1 when this run moved the failing event to the dead letters. */
  readonly deadLettered?: number;
}

/** An event a consumer skipped after `maxAttempts` failures. */
export interface OutboxDeadLetter {
  readonly consumer: string;
  readonly event: OutboxEvent;
  readonly attempts: number;
  readonly error: string | null;
  readonly deadAt: Temporal.Instant;
}

export interface OutboxPurgeOptions {
  /**
   * A consumer that hasn't claimed for this long (a Postgres interval such as
   * `30 days`) no longer holds events back. Defaults to waiting for every
   * consumer.
   */
  readonly ignoreIdle?: string;
}

/**
 * Takes a batch of outbox rows, with the actor and tenant that CloudEvents
 * leave out. Throwing counts a failed attempt: the consumer backs off, then
 * retries one event at a time until the event that fails goes to the dead
 * letters.
 */
export type OutboxHandler = (events: readonly OutboxEvent[]) => unknown;

export interface OutboxRouteOptions
  extends Omit<RelayOptions, "owner">, BlockProblemOptions {
  /** The bearer secret, such as `process.env.CRON_SECRET`. */
  readonly secret: string | undefined;
  /**
   * Consumer name to the sink its events go to, or a handler that takes the
   * rows.
   */
  readonly consumers: Readonly<Record<string, EventSink | OutboxHandler>>;
  readonly onError?: (error: DbError, consumer: string) => void;
}

export interface OutboxRouteResult {
  readonly consumers: Readonly<Record<string, RelayResult>>;
  readonly budgetExhausted: boolean;
}

export interface HistoryFilter extends CursorPageOptions<number> {
  readonly subject?: string;
  readonly type?: string;
  /** Only events after this position. */
  readonly cursor?: number;
  readonly limit?: number;
}

export interface Outbox {
  /** Writes an event in the current transaction and returns its id. */
  emit(
    input: { type: string; payload?: unknown } & EmitOptions,
  ): AsyncResult<string>;
  /** Creates the consumer, or changes its types. Returns its cursor position. */
  register(input: { consumer: string } & RegisterOptions): AsyncResult<number>;
  /** Removes the consumer, so purges stop waiting for it. */
  unregister(consumer: string): AsyncResult<boolean>;
  /**
   * Claims the consumer's next events, sends them to `sink` as CloudEvents and
   * moves the cursor, until none are left or the budget runs out. A sink that
   * throws leaves the batch for a later run with backoff, so delivery is at
   * least once; an event that fails `maxAttempts` times goes to the dead
   * letters.
   */
  relay(
    input: { consumer: string; sink: EventSink } & RelayOptions,
  ): Promise<RelayResult>;
  /**
   * Like `relay`, but hands `handler` the outbox rows themselves, with
   * `actorId`, `tenant` and `key`, for consumers inside the app (search
   * indexing, notifications) that need the actor.
   */
  consume(
    input: { consumer: string; handler: OutboxHandler } & RelayOptions,
  ): Promise<RelayResult>;
  /**
   * A `GET`/`POST` handler for a cron that relays every consumer at once,
   * within one budget.
   */
  relayRoute(
    options: OutboxRouteOptions,
  ): (request: Request) => Promise<Response>;
  history(filter?: HistoryFilter): AsyncResult<readonly OutboxEvent[]>;
  /** The consumer's dead letters, newest first (default 100, at most 1000). */
  deadLetters(input: {
    consumer: string;
    limit?: number | undefined;
  }): AsyncResult<readonly OutboxDeadLetter[]>;
  /**
   * Deletes up to `batch` events (default 10,000) older than `olderThan` that
   * every consumer has passed, and dead letters older than `olderThan`. Call it
   * again while it returns `batch`.
   */
  purge(
    input?: {
      olderThan?: string | undefined;
      batch?: number | undefined;
    } & OutboxPurgeOptions,
  ): AsyncResult<number>;
}

interface OutboxRow {
  readonly position: number;
  readonly id: string | number;
  readonly type: string;
  readonly payload: unknown;
  readonly source?: string | null;
  readonly subject?: string | null;
  readonly tenant?: string | number | null;
  readonly key?: string | null;
  readonly actor_id?: string | null;
  readonly traceparent?: string | null;
  readonly tracestate?: string | null;
  readonly schema_version?: number | null;
  readonly causation_id?: string | null;
  readonly correlation_id?: string | null;
  readonly created_at: string;
}

function isOutboxRow(value: unknown): value is OutboxRow {
  return (
    typeof value === "object" &&
    value !== null &&
    "position" in value &&
    "type" in value &&
    "created_at" in value
  );
}

function toEvent(row: OutboxRow): OutboxEvent {
  const id = String(row.id);

  return {
    position: row.position,
    id,
    type: row.type,
    payload: row.payload,
    source: row.source ?? null,
    subject: row.subject ?? null,
    tenant:
      row.tenant === undefined || row.tenant === null
        ? null
        : String(row.tenant),
    key: row.key ?? null,
    actorId: row.actor_id ?? null,
    createdAt: toInstant(row.created_at),
    ...(typeof row.traceparent === "string"
      ? {
          traceparent: row.traceparent,
          ...(typeof row.tracestate === "string"
            ? { tracestate: row.tracestate }
            : {}),
        }
      : {}),
    // A row from before these columns: version 1, and the start of its chain.
    schemaVersion: row.schema_version ?? 1,
    ...(typeof row.causation_id === "string"
      ? { causationId: row.causation_id }
      : {}),
    correlationId: row.correlation_id ?? id,
  };
}

function toEvents(value: unknown): readonly OutboxEvent[] {
  if (!Array.isArray(value)) {
    return [];
  }

  return value.filter(isOutboxRow).map(toEvent);
}

/**
 * The CloudEvent for an outbox row: the row id as `id` (stable, so receivers
 * can deduplicate), the payload as `data`, the tenant as `partitionkey`, the
 * writing module as `producer`, the event that caused it as `causationid`, the
 * chain both belong to as `correlationid`, and the emitting request's trace
 * context as `traceparent` and `tracestate` (the CloudEvents distributed
 * tracing extension). The actor stays out of the context attributes, which must
 * not carry personal data.
 */
export function outboxCloudEvent(
  event: OutboxEvent,
  options: Pick<OutboxOptions, "source" | "typePrefix" | "dataschema">,
): CloudEvent {
  const dataschema = options.dataschema?.(event);

  return {
    specversion: "1.0",
    id: event.id,
    source: options.source,
    type: `${options.typePrefix ?? DEFAULT_TYPE_PREFIX}.${event.type}`,
    ...(event.subject ? { subject: event.subject } : {}),
    time: event.createdAt.toString(),
    datacontenttype: "application/json",
    data: event.payload,
    ...(dataschema === undefined ? {} : { dataschema }),
    ...(event.tenant ? { partitionkey: event.tenant } : {}),
    ...(event.source ? { producer: event.source } : {}),
    ...(event.causationId ? { causationid: event.causationId } : {}),
    correlationid: event.correlationId,
    ...(event.traceparent ? { traceparent: event.traceparent } : {}),
    ...(event.traceparent && event.tracestate
      ? { tracestate: event.tracestate }
      : {}),
  };
}

/** The outbox functions' argument names, in the order the client passes them. */
const PARAMS: Readonly<Record<string, readonly string[]>> = {
  emit_event: [
    "event_type",
    "payload",
    "subject",
    "tenant",
    "key",
    "source",
    "traceparent",
    "tracestate",
    "schema_version",
    "causation_id",
    "correlation_id",
  ],
  outbox_register: ["consumer", "types", "from_start"],
  outbox_unregister: ["consumer"],
  outbox_claim: ["consumer", "owner", "max_events", "lease"],
  outbox_ack: ["consumer", "owner", "upto"],
  outbox_fail: [
    "consumer",
    "owner",
    "failed",
    "error",
    "max_attempts",
    "max_backoff",
  ],
  outbox_dead_letters: ["consumer", "max_rows"],
  outbox_history: ["subject", "event_type", "after", "max_events"],
  purge_outbox: ["older_than", "batch", "ignore_idle"],
};

function toDeadLetters(value: unknown): readonly OutboxDeadLetter[] {
  if (!Array.isArray(value)) {
    return [];
  }

  return value.flatMap((entry: unknown): OutboxDeadLetter[] => {
    if (typeof entry !== "object" || entry === null) {
      return [];
    }

    const row: Record<string, unknown> = { ...entry };
    const event = row["event"];

    if (!isOutboxRow(event)) {
      return [];
    }

    return [
      {
        consumer: String(row["consumer"]),
        event: toEvent(event),
        attempts: Number(row["attempts"] ?? 0),
        error: typeof row["error"] === "string" ? row["error"] : null,
        deadAt: toInstant(String(row["dead_at"])),
      },
    ];
  });
}

/**
 * The outbox over a `BlockTransport`: `sqlTransport(postgres)` on a server
 * connection, where `emit` joins the caller's transaction, or
 * `rpcTransport(serviceClient)` for apps that reach the database only through
 * the Data API, where `emit` writes in its own transaction.
 */
export function createOutbox(options: OutboxOptions): Outbox {
  applyTemporal(options);

  const callers = {
    user: blockCall(options.transport, options.schema, options.mappers),
    service: blockCall(
      options.service ?? options.transport,
      options.schema,
      options.mappers,
    ),
  };

  /**
   * Calls `fn` with positional `args`, named by `PARAMS`; a failure throws its
   * `DbError`.
   */
  const callAs =
    (as: keyof typeof callers) =>
    async (fn: string, args: unknown[]): Promise<unknown> =>
      callers[as](
        fn,
        Object.fromEntries(
          (PARAMS[fn] ?? []).map((param, index) => [param, args[index]]),
        ),
        (value) => value ?? null,
      ).orThrow();

  const userCall = callAs("user");
  const call = callAs("service");

  const toSink =
    (sink: EventSink): OutboxHandler =>
    (events) =>
      sink.send(events.map((event) => outboxCloudEvent(event, options)));

  const subscribers =
    options.subscribers ?? options.authorization?.delivery?.subscribers;

  /**
   * The events `subscribers` lets `consumer` have; all of them without a
   * policy.
   */
  async function permitted(
    consumer: string,
    events: readonly OutboxEvent[],
  ): Promise<readonly OutboxEvent[]> {
    if (!subscribers) {
      return events;
    }

    const allowed = await Promise.all(
      events.map(async (event) => {
        const subscriber = { principal: consumer, kind: "service" as const };

        const kept = await subscribers(
          {
            type: event.type,
            tenant: event.tenant,
            actorId: event.actorId,
            payload: event.payload,
            subject: event.subject,
          },
          [subscriber],
        );

        return kept.includes(subscriber);
      }),
    );

    return events.filter((_, index) => allowed[index]);
  }

  async function relay(
    consumer: string,
    handler: OutboxHandler,
    relayOptions: RelayOptions = {},
    spent: Budget = budget(relayOptions.budgetMs),
  ): Promise<RelayResult> {
    const owner = relayOptions.owner ?? workerId();
    const batch = relayOptions.batch ?? 100;
    const lease = relayOptions.lease ?? "1 minute";
    let delivered = 0;
    let refused = 0;

    const done = (
      result: Omit<RelayResult, "delivered" | "refused">,
    ): RelayResult => ({
      delivered,
      ...(refused > 0 ? { refused } : {}),
      ...result,
    });

    while (!spent.expired()) {
      let events: readonly OutboxEvent[];

      try {
        events = toEvents(
          await call("outbox_claim", [consumer, owner, batch, lease]),
        );
      } catch (cause) {
        return done({ error: asDbError(cause) });
      }

      const last = events.at(-1);

      if (last === undefined) {
        await call("outbox_ack", [consumer, owner, null]).catch(() => null);
        break;
      }

      let handed: readonly OutboxEvent[];
      let lastAckedPosition: number | undefined;
      let failedPosition: number | undefined;

      try {
        handed = await permitted(consumer, events);

        if (handed.length > 0) {
          for (const item of handed) {
            failedPosition = item.position;
            const outcome: unknown = await handler([item]);

            if (
              typeof outcome === "object" &&
              outcome !== null &&
              "ok" in outcome &&
              outcome.ok === false &&
              "error" in outcome
            ) {
              const { error } = outcome;

              if (
                typeof error === "object" &&
                error !== null &&
                "kind" in error
              ) {
                // SAFETY: a failed Result carries a DbError, which has a kind field.
                throw new DbException(error as DbError);
              }

              throw new Error(String(error));
            }

            lastAckedPosition = item.position;
            delivered += 1;
          }
          failedPosition = undefined;
        }
      } catch (cause) {
        const error = toDbError(cause);

        // Partial acknowledgement (B5): acknowledge up to the last event that
        // succeeded, then fail only the one that threw.
        if (lastAckedPosition !== undefined) {
          await call("outbox_ack", [
            consumer,
            owner,
            lastAckedPosition,
          ]).catch(() => null);
        }

        const state = await call("outbox_fail", [
          consumer,
          owner,
          failedPosition ?? (events.length === 1 ? last.position : null),
          error.message,
          relayOptions.maxAttempts ?? 10,
          relayOptions.maxBackoff ?? "10 minutes",
        ]).catch(() => null);

        return state === "dead"
          ? done({ error, deadLettered: 1 })
          : done({ error });
      }

      try {
        await call("outbox_ack", [consumer, owner, last.position]);
      } catch (cause) {
        return done({ error: asDbError(cause) });
      }

      refused += events.length - handed.length;

      if (events.length < batch) {
        break;
      }
    }

    return done({});
  }

  const client: Outbox = {
    emit: ({ type, payload = {}, ...emitOptions }) =>
      run(async () =>
        String(
          await userCall("emit_event", [
            type,
            payload,
            emitOptions.subject ?? null,
            emitOptions.tenant ?? null,
            emitOptions.key ?? null,
            emitOptions.source ?? null,
            emitOptions.traceparent ?? null,
            emitOptions.tracestate ?? null,
            // Left out when unset, so a database from before version 8 of the
            // module takes the call too.
            emitOptions.schemaVersion,
            emitOptions.causationId,
            emitOptions.correlationId,
          ]),
        ),
      ),
    register: ({ consumer, ...registerOptions }) =>
      run(async () =>
        Number(
          await call("outbox_register", [
            consumer,
            registerOptions.types ?? null,
            registerOptions.fromStart ?? false,
          ]),
        ),
      ),
    unregister: (consumer) =>
      run(async () => (await call("outbox_unregister", [consumer])) === true),
    relay: ({ consumer, sink, ...relayOptions }) =>
      relay(consumer, toSink(sink), relayOptions),
    consume: ({ consumer, handler, ...relayOptions }) =>
      relay(consumer, handler, relayOptions),
    relayRoute(routeOptions) {
      return cronRoute(
        {
          name: "relay",
          secret: routeOptions.secret,
          problem: routeOptions.problem,
        },
        async () => {
          const spent = budget(routeOptions.budgetMs ?? 50_000);
          // Each consumer has its own cursor and lease, so they relay side by
          // side within the one budget.
          const entries = Object.entries(routeOptions.consumers);

          const relayed = await Promise.all(
            entries.map(async ([consumer, sink]) => {
              const result = await relay(
                consumer,
                typeof sink === "function" ? sink : toSink(sink),
                routeOptions,
                spent,
              );

              if (result.error) {
                routeOptions.onError?.(result.error, consumer);
              }

              return result;
            }),
          );

          const results: Record<string, RelayResult> = {};

          for (const [index, [consumer]] of entries.entries()) {
            results[consumer] = relayed[index]!;
          }

          const result: OutboxRouteResult = {
            consumers: results,
            budgetExhausted: spent.expired(),
          };

          return Response.json(result);
        },
      );
    },
    history: (filter = {}) =>
      run(async () =>
        toEvents(
          await userCall("outbox_history", [
            filter.subject ?? null,
            filter.type ?? null,
            pageOf(filter).cursor ?? 0,
            filter.limit ?? 100,
          ]),
        ),
      ),
    deadLetters: ({ consumer, limit }) =>
      run(async () =>
        toDeadLetters(
          await call("outbox_dead_letters", [consumer, limit ?? 100]),
        ),
      ),
    purge: ({ olderThan, batch, ...purgeOptions } = {}) =>
      run(async () =>
        Number(
          await call("purge_outbox", [
            olderThan ?? null,
            batch ?? null,
            purgeOptions.ignoreIdle ?? null,
          ]),
        ),
      ),
  };

  const logger = options.logger ?? consoleLogger;

  const hooked = withBlockHooks(client, options.hooks, {
    block: "outbox",
    logger,
  });

  return withBlockHooks(
    hooked,
    kickHooks<Outbox, "outbox">(
      options.kick && kicker(options.kick, logger, "outbox"),
      ["emit"],
      () => "outbox",
    ),
    { block: "outbox", logger },
  );
}
