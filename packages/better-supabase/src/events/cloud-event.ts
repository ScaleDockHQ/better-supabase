import type { BlockEvent, BlockEventPattern } from "../core/block-events.ts";
import type { EventHub } from "../core/events.ts";

import { matchesEventType } from "../core/event-pattern.ts";

/** A CloudEvents 1.0 event. Extension attributes are lowercase alphanumerics. */
export interface CloudEvent<T = unknown> {
  readonly specversion: "1.0";
  readonly id: string;
  readonly source: string;
  readonly type: string;
  readonly subject?: string;
  readonly time?: string;
  readonly datacontenttype?: string;
  readonly dataschema?: string;
  readonly data?: T;
  readonly [extension: string]: unknown;
}

/** The CloudEvents type prefix when no `typePrefix` is set. */
export const DEFAULT_TYPE_PREFIX = "dev.better-supabase";

/**
 * `type` without `typePrefix` and its dot, as sinks store it. Other types come
 * back unchanged.
 */
export function stripTypePrefix(
  type: string,
  typePrefix: string = DEFAULT_TYPE_PREFIX,
): string {
  const prefix = `${typePrefix.replace(/\.$/, "")}.`;

  return type.startsWith(prefix) ? type.slice(prefix.length) : type;
}

/** The event's type without `typePrefix`. */
export function eventTypeOf(
  event: CloudEvent,
  typePrefix: string = DEFAULT_TYPE_PREFIX,
): string {
  return stripTypePrefix(event.type, typePrefix);
}

export interface CloudEventOptions {
  /** URI-reference of the producer, e.g. `https://crm.example.com` or `/crm`. */
  readonly source: string;
  /** Replaces the `dev.better-supabase` type prefix. */
  readonly typePrefix?: string;
  readonly id?: () => string;
  readonly now?: () => Temporal.Instant;
  /**
   * The `dataschema` attribute: the URI (or `$id`) of the JSON Schema the
   * event's `data` conforms to, e.g. a schema emitted next to an AsyncAPI
   * document. A function picks one per event type and leaves it out by
   * returning `undefined`. Defaults to none.
   */
  readonly dataschema?:
    | string
    | ((event: DataschemaContext) => string | undefined);
}

/** What a `dataschema` function sees of an event. */
export interface DataschemaContext {
  /** The CloudEvents `type`, with the configured prefix. */
  readonly type: string;
  /** App key of the mutated table, for row events. */
  readonly table?: string;
}

/** The `dataschema` attribute for an event, or nothing. */
export function dataschemaOf(
  options: Pick<CloudEventOptions, "dataschema">,
  event: DataschemaContext,
): { readonly dataschema?: string } {
  const uri =
    typeof options.dataschema === "function"
      ? options.dataschema(event)
      : options.dataschema;

  return uri === undefined ? {} : { dataschema: uri };
}

/** Sends events somewhere: a queue, a bus, an outbox table, an HTTP endpoint. */
export interface EventSink {
  send(events: readonly CloudEvent[]): void | Promise<void>;
}

/**
 * A block event as a CloudEvent: `dev.better-supabase.support_session.started`
 * with the event data and the actor (`actorId`) as `data`, the tenant as
 * `partitionkey`, the event that caused it as `causationid` and the chain it
 * belongs to as `correlationid` (its own id when it starts one).
 */
export function blockCloudEvent(
  event: BlockEvent,
  options: CloudEventOptions,
): CloudEvent {
  const type = `${options.typePrefix ?? DEFAULT_TYPE_PREFIX}.${event.type}`;
  const id = options.id?.() ?? event.id;

  return {
    specversion: "1.0",
    id,
    source: options.source,
    type,
    ...(event.subject ? { subject: event.subject } : {}),
    time: (options.now?.() ?? event.time).toString(),
    datacontenttype: "application/json",
    ...dataschemaOf(options, { type }),
    data:
      event.actorId || event.impersonatedBy
        ? {
            ...event.data,
            ...(event.actorId ? { actorId: event.actorId } : {}),
            ...(event.impersonatedBy
              ? { impersonatedBy: event.impersonatedBy }
              : {}),
          }
        : event.data,
    ...(event.tenant ? { partitionkey: event.tenant } : {}),
    ...(event.causationId ? { causationid: event.causationId } : {}),
    correlationid: event.correlationId ?? id,
  };
}

export interface ForwardBlockOptions extends CloudEventOptions {
  /** Only forward events that match, e.g. `support_session.*`. Defaults to all. */
  readonly types?: readonly BlockEventPattern[];
  /** Sink failures never fail the block call. Defaults to the `Logger`. */
  readonly onError?: (error: unknown, events: readonly CloudEvent[]) => void;
}

/**
 * Sends a CloudEvent for every block event (`support_session.*`,
 * `organization.*`, ...) to `sink`. Returns a function that stops forwarding.
 * Like `forwardMutations`, sends are tracked on `betterSupabase.events`.
 */
export function forwardBlockEvents(
  betterSupabase: { readonly events: EventHub },
  sink: EventSink,
  options: ForwardBlockOptions,
): () => void {
  const types = options.types;

  return betterSupabase.events.on("block", (event) => {
    if (
      types &&
      !types.some((pattern) => matchesEventType(pattern, event.type))
    ) {
      return;
    }

    const events = [blockCloudEvent(event, options)];

    const report = (error: unknown) => {
      (
        options.onError ??
        ((cause) => {
          betterSupabase.events.logger.error("event sink failed", { cause });
        })
      )(error, events);
    };

    try {
      betterSupabase.events.track(
        Promise.resolve(sink.send(events)).catch(report),
      );
    } catch (error) {
      report(error);
    }
  });
}
