/**
 * Event maps: the types a block or an app emits and the data of each. Kept
 * apart from `block-events.ts` so a block's `events.ts` pulls in no runtime
 * beyond `defineEvents`.
 */

import type { StandardSchemaV1 } from "@standard-schema/spec";

/** Event type to its data, such as `{ "message.sent": MessageEventData }`. */
export type EventMap = { readonly [type: string]: object };

declare const EVENT_DATA: unique symbol;

/** One event in `defineEvents`, carrying only its data type. */
export interface EventSpec<T extends object> {
  readonly [EVENT_DATA]?: T;
  /** `true` when the event is part of the block's public webhook catalog. */
  readonly public?: boolean;
  /** The version of the data, when it is past 1. */
  readonly version?: number;
  /** The schema the data type was read from, when `event` got one. */
  readonly schema?: StandardSchemaV1<unknown, T>;
}

/** What `event` takes besides the data type. */
export interface EventOptions {
  /**
   * `true` marks the event as one an app may expose to webhook subscribers (ADR
   * 0919). `webhookEventCatalog` lists these.
   */
  readonly public?: boolean;
  /**
   * The version of the event's data. Default: 1. Raise it for a change a
   * receiver of the last version can't read: a key removed, renamed or of
   * another type. A new key needs no version.
   */
  readonly version?: number;
}

/**
 * One event for `defineEvents`: its data as a type (`event<T>()`), or as a
 * Standard Schema, whose output is the data type. `eventCatalog` documents the
 * second with the JSON Schema the validator writes.
 */
/*#__NO_SIDE_EFFECTS__*/
export function event<T extends object>(options?: EventOptions): EventSpec<T>;
export function event<T extends object>(
  schema: StandardSchemaV1<unknown, T>,
  options?: EventOptions,
): EventSpec<T>;
export function event<T extends object>(
  first?: EventOptions | StandardSchemaV1<unknown, T>,
  second?: EventOptions,
): EventSpec<T> {
  const schema =
    first !== undefined && "~standard" in first ? first : undefined;

  const options = first === undefined || "~standard" in first ? second : first;

  const version = options?.version ?? 1;

  return {
    ...(options?.public === true ? { public: true } : {}),
    ...(version === 1 ? {} : { version }),
    ...(schema === undefined ? {} : { schema }),
  };
}

/**
 * A set of event types and, in its type, their data: a block's own events (the
 * manifest's `events`) or the app's (`defineEvents`). `types` lists the types
 * at runtime.
 */
export interface Events<M extends EventMap = EventMap> {
  /** The event types, the keys of `M`. */
  readonly types: readonly string[];
  /** The types marked `public`: the block's webhook event catalog. */
  readonly public?: readonly string[];
  /** The version of each type past 1. */
  readonly versions?: Readonly<Record<string, number>>;
  /** The schema of each type declared with one. */
  readonly schemas?: Readonly<Record<string, StandardSchemaV1>>;
  /** Carries `M` in the type only; always absent. */
  readonly "~map"?: M;
}

/** The event map an `Events` value carries. */
export type EventMapOf<E> = E extends Events<infer M> ? M : never;

type DataOf<S> = S extends EventSpec<infer T> ? T : never;

/**
 * Declares events by type, so blocks, `defineBlocks` and `onBlockEvent` type
 * their data: `defineEvents({ "invoice.sent": event<{ invoiceId: string }>()
 * })`.
 */
/*#__NO_SIDE_EFFECTS__*/
export function defineEvents<
  const S extends Readonly<Record<string, EventSpec<object>>>,
>(spec: S): Events<{ readonly [K in keyof S & string]: DataOf<S[K]> }> {
  const types = Object.keys(spec);

  return eventsOf(
    types,
    types.filter((type) => spec[type]?.public === true),
    valuesOf(types, (type) => spec[type]?.version),
    valuesOf(types, (type) => spec[type]?.schema),
  );
}

function valuesOf<V>(
  types: readonly string[],
  value: (type: string) => V | undefined,
): Readonly<Record<string, V>> {
  return Object.fromEntries(
    types.flatMap((type) => {
      const found = value(type);

      return found === undefined ? [] : [[type, found] as const];
    }),
  );
}

function merged<V>(
  maps: readonly (Readonly<Record<string, V>> | undefined)[],
): Readonly<Record<string, V>> {
  return Object.fromEntries(maps.flatMap((map) => Object.entries(map ?? {})));
}

/** Only the fields with something in them, so an `Events` stays small. */
function eventsOf(
  types: readonly string[],
  published: readonly string[],
  versions: Readonly<Record<string, number>>,
  schemas: Readonly<Record<string, StandardSchemaV1>>,
): Omit<Events, "~map"> {
  return {
    types,
    ...(published.length === 0 ? {} : { public: published }),
    ...(Object.keys(versions).length === 0 ? {} : { versions }),
    ...(Object.keys(schemas).length === 0 ? {} : { schemas }),
  };
}

type UnionToIntersection<U> = (
  U extends unknown ? (value: U) => void : never
) extends (value: infer I) => void
  ? I
  : never;

/** One map with the events of every `Events` in the tuple. */
export type MergedEventMap<E extends readonly Events[]> = E extends readonly []
  ? Record<never, never>
  : UnionToIntersection<EventMapOf<E[number]>> extends infer M extends EventMap
    ? M
    : never;

/** Several `Events` as one, such as a block's events and the app's own. */
export function mergeEvents<const E extends readonly Events[]>(
  ...events: E
): Events<MergedEventMap<E>> {
  const types = [...new Set(events.flatMap((each) => each.types))];

  const published = [...new Set(events.flatMap((each) => each.public ?? []))];

  return eventsOf(
    types,
    published,
    merged(events.map((each) => each.versions)),
    merged(events.map((each) => each.schemas)),
  );
}
