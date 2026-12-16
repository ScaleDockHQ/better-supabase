import type { CredentialRef } from "../credentials/provider.ts";
import type { BlockTenantOptions } from "./block-tenant.ts";
import type { BlockTransport } from "./block-transport.ts";
import type { DbError, ErrorMapper } from "./errors.ts";
import type { PageSort, SortReport } from "./page-sort.ts";
import type { Result } from "./result.ts";

import { fromPgError } from "../postgres/pg-error.ts";
import { rawError } from "./block-transport.ts";
import { encodePageCursor } from "./cursor.ts";
import { errorText } from "./error-text.ts";
import { dbError, dbErrorOf, mapDbError } from "./errors.ts";
import { isRecord } from "./guards.ts";
import { AsyncResult, err, ok, toDbError } from "./result.ts";
import { temporal } from "./temporal-required.ts";
import { provideTemporal } from "./temporal.ts";

export { portOf } from "./port.ts";

export { MAX_PAGE_SORTS, sortsOf } from "./page-sort.ts";

export type { PageSort, SortReport } from "./page-sort.ts";

/** The `temporal` option every block creator takes. */
export interface BlockTemporalOptions {
  /**
   * The Temporal namespace for runtimes without a global one, such as `import {
   * Temporal } from "temporal-polyfill"`. Blocks use it instead of
   * `globalThis.Temporal`, which stays untouched; like `createSupabase(schema,
   * { temporal })`, it applies to the whole process.
   */
  readonly temporal?: typeof Temporal;
}

/** The options every block creator shares. */
export interface BlockOptions extends BlockTemporalOptions, BlockTenantOptions {
  /**
   * `sqlTransport(ctx.postgres)` for members, or `rpcTransport` over an API
   * schema.
   */
  readonly transport: BlockTransport;
  /**
   * The transport for service-only calls (jobs, purges). Defaults to
   * `transport`.
   */
  readonly service?: BlockTransport;
  /** The module's schema, or its API schema. Default `better_supabase`. */
  readonly schema?: string;
  /** Error mappers that run before the built-in ones. */
  readonly mappers?: readonly ErrorMapper[];
  /**
   * The locale of the user the blocks work for, such as `nl`. `createBlocks`
   * hands it to `hintMessages` and every block creator reads it from its
   * options.
   */
  readonly locale?: string;
  /**
   * Words a database error's hint code in `locale`. Return `undefined` to keep
   * the English message. It runs after `mappers`, on errors raised in SQL.
   */
  readonly hintMessages?: BlockMessages;
}

/** Words a hint code: `(hint, locale, english)` is the message to show. */
export type BlockMessages = (
  hint: string,
  locale: string | undefined,
  english: string,
) => string | undefined;

/**
 * `options.mappers` plus a last mapper that rewords an error through
 * `options.hintMessages`, when it is set.
 */
export function localizedMappers(
  options: Pick<BlockOptions, "mappers" | "locale" | "hintMessages">,
): readonly ErrorMapper[] | undefined {
  const { hintMessages, locale, mappers } = options;

  if (hintMessages === undefined) {
    return mappers;
  }

  const reword: ErrorMapper = (_raw, fallback) => {
    const message =
      fallback.hint === undefined
        ? undefined
        : hintMessages(fallback.hint, locale, fallback.message);

    return message === undefined ? undefined : { ...fallback, message };
  };

  return [...(mappers ?? []), reword];
}

/** Provides `options.temporal`, when set, for the block's time values. */
export function applyTemporal(options: BlockTemporalOptions | undefined): void {
  if (options?.temporal !== undefined) {
    provideTemporal(options.temporal);
  }
}

/** The block schema when the options name none. */
export const DEFAULT_BLOCK_SCHEMA = "better_supabase";

/** Calls one block function and maps a rejection to a `DbError`. */
export type BlockCall = <T>(
  fn: string,
  args: Readonly<Record<string, unknown>>,
  then: (value: unknown) => T | Promise<T>,
) => AsyncResult<T>;

/**
 * A thrown error as a `DbError`: a database error goes through the app's
 * mappers first, and a `DbError` a transport already built stays as it is.
 */
export function toBlockError(
  cause: unknown,
  mappers: readonly ErrorMapper[] = [],
): DbError {
  const known = dbErrorOf(cause);

  if (known) {
    return known;
  }

  const raw = rawError(cause);

  return raw ? mapDbError(raw, mappers) : toDbError(cause);
}

/**
 * A `BlockCall` over `transport`, in `schema`, with the app's error mappers
 * first.
 */
export function blockCall(
  transport: BlockTransport,
  schema: string = DEFAULT_BLOCK_SCHEMA,
  mappers: readonly ErrorMapper[] = [],
): BlockCall {
  return (fn, args, then) =>
    AsyncResult.from(async () => {
      let value: unknown;

      try {
        value = await transport.call(schema, fn, args);
      } catch (cause) {
        return err(toBlockError(cause, mappers));
      }

      return ok(await then(value));
    });
}

/** A time budget for a drain loop, which stops claiming work once it is spent. */
export interface Budget {
  /** Epoch milliseconds; `Infinity` for no budget. */
  readonly deadline: number;
  /** Whether the budget is spent. */
  expired(): boolean;
  /** Milliseconds left; `Infinity` for no budget. */
  remaining(): number;
}

/**
 * A budget of `ms` milliseconds from now, or none for `undefined`. `now` is
 * injectable for tests.
 */
export function budget(
  ms: number | undefined,
  now: () => number = Date.now,
): Budget {
  const deadline = ms === undefined ? Number.POSITIVE_INFINITY : now() + ms;

  return {
    deadline,
    expired: () => now() >= deadline,
    remaining: () => deadline - now(),
  };
}

/**
 * Calls `extend` at half the lease (at least every second) until the returned
 * function is called, so work that outlasts its lease keeps it.
 */
export function leaseHeartbeat(
  leaseSeconds: number,
  extend: () => void,
): () => void {
  const timer = setInterval(extend, Math.max(1000, (leaseSeconds * 1000) / 2));

  return () => {
    clearInterval(timer);
  };
}

export { errorText, isRecord };

export const textOf = (value: unknown): string =>
  typeof value === "string" ? value : String(value);

export const optionalText = (value: unknown): string | undefined =>
  value === null || value === undefined ? undefined : textOf(value);

/** A function result that must be an object. */
export function recordOf(value: unknown, fn: string): Record<string, unknown> {
  if (!isRecord(value)) {
    throw new TypeError(`${fn} returned ${JSON.stringify(value)}`);
  }

  return value;
}

/** A function result that must be an array of objects. */
export function recordsOf(
  value: unknown,
  fn: string,
): Record<string, unknown>[] {
  if (value === null || value === undefined) {
    return [];
  }

  if (!Array.isArray(value) || !value.every(isRecord)) {
    throw new TypeError(`${fn} returned ${JSON.stringify(value)}`);
  }

  return value;
}

/**
 * One page of a list read with `{ paged: true }` (ADR 0637). `nextCursor` is an
 * opaque string that goes back as `after` for the next page; `total` is present
 * when the read asked for it and stops at `totalCap`, with `totalCapped` set
 * when it did.
 */
export interface ListPage<Item> {
  readonly items: readonly Item[];
  readonly hasMore: boolean;
  /**
   * The cursor of the next page, or `null` on the last one. It is opaque: pass
   * it back as `after` unchanged and never build one.
   */
  readonly nextCursor: string | null;
  readonly total?: number;
  readonly totalCapped?: boolean;
  /**
   * Which of the requested sorts the page was ordered by (ADR 0896). Present
   * when the read asked for a sort. A block whose `page` reads one sort lists
   * the first in `applied` and the rest in `ignored`, so a list of sorts that
   * the block cannot honor is never dropped silently.
   */
  readonly sorted?: SortReport;
}

/**
 * The options every block's `page` takes (ADR 0690): free text, a sort or a
 * list of sorts (ADR 0896), filters whose values are lists, a keyset cursor and
 * a page size. A filter with several values matches any of them.
 */
export interface PageOptions {
  /** Free text matched against the entity's searchable columns. */
  readonly q?: string;
  /**
   * A sortable column from the entity's `sorts` and its direction, or a list of
   * them (at most `MAX_PAGE_SORTS`, no column twice). A block whose `page`
   * reads one sort orders by the first term; `ListPage.sorted` says so.
   */
  readonly sort?: PageSort | readonly PageSort[];
  /** Column to the values it may hold (any of them matches). */
  readonly filters?: Readonly<Record<string, readonly string[]>>;
  /**
   * The previous page's `nextCursor`, as it was returned. A string that no page
   * returned fails the read with `invalid_input` (`CURSOR_INVALID`).
   */
  readonly after?: string;
  /** The most items to return. Each entity documents its default and cap. */
  readonly limit?: number;
}

/**
 * A count with the honesty flag: `exact` is `false` when the count stopped at a
 * cap or came from an estimate.
 */
export interface Count {
  readonly value: number;
  readonly exact: boolean;
}

/** One value of a facet and how many rows hold it. */
export interface FacetValue {
  readonly value: string;
  readonly count: Count;
}

/**
 * The values of one facet column under the same filters as the page, from
 * `facets(options)`.
 */
export interface FacetResult {
  readonly facet: string;
  readonly values: readonly FacetValue[];
}

/** A paged list result with its rows left as they are. */
export function pageRowsOf(
  value: unknown,
  fn: string,
): ListPage<Record<string, unknown>> {
  const page = recordOf(value, fn);
  const cursor = page["nextCursor"];
  const total = page["total"];

  return {
    items: recordsOf(page["items"], fn),
    hasMore: page["hasMore"] === true,
    nextCursor: Array.isArray(cursor)
      ? encodePageCursor(cursor.map(textOf))
      : null,
    ...(typeof total === "number"
      ? { total, totalCapped: page["totalCapped"] === true }
      : {}),
  };
}

export const stringsOf = (value: unknown): readonly string[] =>
  Array.isArray(value) ? value.map(textOf) : [];

/** `value` when it is one of `values`, otherwise `fallback`. */
export function oneOf<T extends string>(
  value: unknown,
  values: readonly T[],
  fallback: T,
): T {
  return values.find((item) => item === value) ?? fallback;
}

/** `value` when it is one of `values`; throws for anything else. */
export function enumOrThrow<T extends string>(
  value: unknown,
  values: readonly T[],
  what: string,
): T {
  const found = values.find((item) => item === value);

  if (found === undefined) {
    throw new TypeError(`unknown ${what} "${String(value)}"`);
  }

  return found;
}

/** A jsonb object column, or an empty object for anything else. */
export const recordOrEmpty = (
  value: unknown,
): Readonly<Record<string, unknown>> => (isRecord(value) ? value : {});

/** A `credential_ref` column, or `undefined` when it names no provider. */
export function credentialRefOf(value: unknown): CredentialRef | undefined {
  if (!isRecord(value) || typeof value["provider"] !== "string") {
    return undefined;
  }

  return { ...value, provider: value["provider"] };
}

/** The `not_found` error a block returns for a row the caller can't see. */
export const notFoundError = (message: string, hint?: string): DbError =>
  dbError("not_found", message, hint === undefined ? {} : { hint });

/**
 * The row a `get_*` function returned, mapped by `read`, or a `not_found` error
 * when it returned null (ADR 1077).
 */
export function foundRow<T>(
  result: AsyncResult<unknown>,
  message: string,
  read: (value: Record<string, unknown>) => T,
): AsyncResult<T> {
  return result.andThen((value) =>
    isRecord(value)
      ? AsyncResult.ok(read(value))
      : AsyncResult.err(notFoundError(message)),
  );
}

/** A `timestamptz` from jsonb or `pg`, or `undefined` for null. */
export const optionalInstant = (value: unknown): Temporal.Instant | undefined =>
  value === null || value === undefined
    ? undefined
    : value instanceof Date || typeof value === "string"
      ? toInstant(value)
      : undefined;

/** Text from jsonb, or `null` when it is missing or not text. */
export const nullableText = (value: unknown): string | null =>
  optionalText(value) ?? null;

/** A `timestamptz` from jsonb or `pg`, or `null` when it is missing. */
export const nullableInstant = (value: unknown): Temporal.Instant | null =>
  optionalInstant(value) ?? null;

/** A `timestamptz` that must be there; throws when it is null or missing. */
export function requiredInstant(
  value: unknown,
  field: string,
): Temporal.Instant {
  const instant = optionalInstant(value);

  if (instant === undefined) {
    throw new TypeError(`${field} is missing`);
  }

  return instant;
}

/** A `timestamptz` from jsonb or `pg`; throws for null or text that isn't one. */
export const instantOf = (value: unknown): Temporal.Instant =>
  value instanceof Date ? toInstant(value) : toInstant(textOf(value));

const INTEGER = /^-?\d+$/;

/**
 * An optional `int8` from jsonb or `pg`, or `undefined` for null. Block
 * functions send `int8` as text because a JSON number loses precision past
 * 2^53, so a number here is refused instead of read rounded.
 */
export function optionalBigintOf(
  value: unknown,
  field: string,
): bigint | undefined {
  if (value === null || value === undefined) {
    return undefined;
  }

  if (typeof value === "bigint") {
    return value;
  }

  if (typeof value === "string" && INTEGER.test(value)) {
    return BigInt(value);
  }

  throw new TypeError(
    `${field} must be an integer sent as text, got ${typeof value === "string" ? JSON.stringify(value) : typeof value}`,
  );
}

/** An `int8` that must be there; see `optionalBigintOf`. */
export function bigintOf(value: unknown, field: string): bigint {
  const found = optionalBigintOf(value, field);

  if (found === undefined) {
    throw new TypeError(`${field} is missing`);
  }

  return found;
}

/** An optional `timestamptz` as text for a function argument. */
export const instantArg = (
  value: Temporal.Instant | undefined | null,
): string | null | undefined =>
  value === undefined ? undefined : value === null ? null : value.toString();

/** SHA-256 of `value` as lowercase hex, with WebCrypto. */
export async function sha256Hex(value: string): Promise<string> {
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(value),
  );

  return [...new Uint8Array(digest)]
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}

/** `bytes` random bytes as base64url, for secrets and codes. */
export function randomToken(bytes = 24): string {
  const data = crypto.getRandomValues(new Uint8Array(bytes));
  let binary = "";

  for (const byte of data) {
    binary += String.fromCodePoint(byte);
  }

  return btoa(binary)
    .replaceAll("+", "-")
    .replaceAll("/", "_")
    .replace(/[=]+$/, "");
}

export function asDbError(cause: unknown): DbError {
  const raw = fromPgError(cause);

  return raw ? mapDbError(raw) : toDbError(cause);
}

export function run<T>(fn: () => Promise<T>): AsyncResult<T> {
  return AsyncResult.from(async () => {
    try {
      return ok(await fn());
    } catch (cause) {
      return err(asDbError(cause));
    }
  });
}

/**
 * The body of a request or response, or `undefined` once it is longer than
 * `limit` bytes. A larger `Content-Length` is refused before reading; otherwise
 * reading stops at the limit, so a body without one can't fill memory.
 */
export async function bytesCapped(
  message: Request | Response,
  limit: number,
): Promise<Uint8Array<ArrayBuffer> | undefined> {
  const length = Number(message.headers.get("content-length") ?? Number.NaN);

  if (Number.isFinite(length) && length > limit) {
    return undefined;
  }

  if (!message.body) {
    return new Uint8Array();
  }

  const reader = message.body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;

  for (;;) {
    const { done, value } = await reader.read();

    if (done) {
      break;
    }

    size += value.byteLength;

    if (size > limit) {
      // Not awaited: a branch of a cloned request settles its cancel only
      // once the other branch is cancelled too.
      void reader.cancel().catch(() => undefined);

      return undefined;
    }

    chunks.push(value);
  }

  const bytes = new Uint8Array(size);
  let offset = 0;

  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }

  return bytes;
}

/** `bytesCapped` of a request, as text. */
export async function getBodyCapped(
  request: Request,
  limit: number,
): Promise<string | undefined> {
  const bytes = await bytesCapped(request, limit);

  return bytes && new TextDecoder().decode(bytes);
}

export function seconds(value: number | string): string {
  return typeof value === "number" ? `${String(value)} seconds` : value;
}

export function workerId(): string {
  return `worker-${crypto.randomUUID().slice(0, 8)}`;
}

/**
 * Runs `fn` over `items` with at most `limit` calls in flight. After the first
 * rejection no new item starts; the ones running finish, then it rethrows.
 */
export async function eachLimit<T>(
  items: readonly T[],
  limit: number,
  fn: (item: T, index: number) => Promise<void>,
): Promise<void> {
  let next = 0;
  let failure: { cause: unknown } | undefined;

  const lane = async (): Promise<void> => {
    while (failure === undefined && next < items.length) {
      const index = next;
      next += 1;

      try {
        await fn(items[index]!, index);
      } catch (cause) {
        failure ??= { cause };
      }
    }
  };

  await Promise.all(
    Array.from({ length: Math.min(Math.max(1, limit), items.length) }, lane),
  );

  if (failure) {
    throw failure.cause;
  }
}

export const sleep = (ms: number, signal?: AbortSignal): Promise<void> =>
  new Promise((resolve) => {
    if (signal?.aborted) {
      resolve();

      return;
    }

    const timer = setTimeout(done, ms);

    function done(): void {
      clearTimeout(timer);
      signal?.removeEventListener("abort", done);
      resolve();
    }

    signal?.addEventListener("abort", done, { once: true });
  });

/**
 * Pgmq and the inbox return `timestamptz` as text over RPC and as `Date` from
 * `pg`.
 */
export const toInstant = (value: Date | string): Temporal.Instant =>
  value instanceof Date
    ? temporal().Instant.fromEpochMilliseconds(value.getTime())
    : temporal().Instant.from(value);

const INTERVAL_UNITS: Readonly<Record<string, "years" | "months" | "days">> = {
  year: "years",
  years: "years",
  mon: "months",
  mons: "months",
  day: "days",
  days: "days",
};

const INTERVAL_TIME = /^([+-])?(\d+):(\d{2}):(\d{2})(?:\.(\d{1,9}))?$/;

const ISO_FIELD = /(-?\d+(?:\.\d+)?)([YMWDHS])/g;

const ISO_DATE_UNITS: Readonly<Record<string, string>> = {
  Y: "years",
  M: "months",
  W: "weeks",
  D: "days",
};

const ISO_TIME_UNITS: Readonly<Record<string, string>> = {
  H: "hours",
  M: "minutes",
  S: "seconds",
};

/** `P-1DT-2H`, the form Postgres prints a negative ISO interval in. */
function signedIsoDuration(text: string): Temporal.Duration {
  const [date = "", time = ""] = text.slice(1).split("T");
  const fields: Record<string, number> = {};

  for (const [part, names] of [
    [date, ISO_DATE_UNITS],
    [time, ISO_TIME_UNITS],
  ] as const) {
    for (const [, amount = "0", unit = ""] of part.matchAll(ISO_FIELD)) {
      const name = names[unit];

      if (name === undefined) {
        throw new TypeError(`${text} is not an interval`);
      }

      fields[name] = Number(amount);
    }
  }

  return durationOfFields(fields, text);
}

/**
 * `fields` as a Duration. Postgres lets an interval mix signs (`1 day
 * -01:00:00`), which Temporal refuses, so days then fold into hours; months
 * can't fold and stay an error.
 */
function durationOfFields(
  fields: Readonly<Record<string, number>>,
  text: string,
): Temporal.Duration {
  const { seconds = 0, ...rest } = fields;
  const whole = Math.trunc(seconds);
  const nanos = Math.round((seconds - whole) * 1e9);

  const exact: Record<string, number> = {
    ...rest,
    seconds: whole,
    milliseconds: Math.trunc(nanos / 1e6),
    microseconds: Math.trunc((nanos % 1e6) / 1e3),
    nanoseconds: nanos % 1e3,
  };

  const signs = new Set(
    Object.values(exact)
      .filter((value) => value !== 0)
      .map(Math.sign),
  );

  if (signs.size > 1 && !exact["months"] && !exact["years"]) {
    exact["hours"] = (exact["hours"] ?? 0) + (exact["days"] ?? 0) * 24;
    exact["days"] = 0;
  }

  try {
    return temporal().Duration.from(exact);
  } catch {
    throw new TypeError(`${text} can't be held by a Temporal.Duration`);
  }
}

/**
 * An `interval` from jsonb or `pg` as a `Temporal.Duration`: Postgres's own
 * output (`1 day 02:30:00`, `-00:30:00`) or ISO 8601 (`P1DT2H30M`, `P-1D`).
 * Throws for anything else.
 */
export function intervalOf(value: unknown): Temporal.Duration {
  const text = textOf(value).trim();

  if (/^-?P/.test(text)) {
    return text.slice(text.startsWith("-") ? 1 : 0).includes("-")
      ? signedIsoDuration(text)
      : temporal().Duration.from(text);
  }

  const fields: Record<string, number> = {};
  const tokens = text.split(/\s+/).filter((token) => token !== "");

  for (let index = 0; index < tokens.length; index += 1) {
    const token = tokens[index] ?? "";
    const time = INTERVAL_TIME.exec(token);

    if (time) {
      const sign = time[1] === "-" ? -1 : 1;
      fields["hours"] = sign * Number(time[2]);
      fields["minutes"] = sign * Number(time[3]);
      fields["seconds"] = sign * Number(`${time[4] ?? "0"}.${time[5] ?? "0"}`);
      continue;
    }

    const unit = INTERVAL_UNITS[tokens[index + 1] ?? ""];

    if (unit === undefined || !/^[+-]?\d+$/.test(token)) {
      throw new TypeError(`${text} is not an interval`);
    }

    fields[unit] = Number(token);
    index += 1;
  }

  return durationOfFields(fields, text);
}

/**
 * Returns an injectable after checking its optional `apiVersion`. An omitted
 * version means 1; a version outside `accepted` (default `[1]`) throws, so an
 * injectable built for a newer contract fails at construction instead of
 * mid-call.
 */
export function injectableOf<T extends { readonly apiVersion?: number }>(
  what: string,
  value: T,
  accepted?: readonly number[],
): T;
export function injectableOf<T extends { readonly apiVersion?: number }>(
  what: string,
  value: T | undefined,
  accepted?: readonly number[],
): T | undefined;
export function injectableOf<T extends { readonly apiVersion?: number }>(
  what: string,
  value: T | undefined,
  accepted: readonly number[] = [1],
): T | undefined {
  if (value === undefined) {
    return undefined;
  }

  const version: unknown = value.apiVersion;

  if (
    version !== undefined &&
    !(typeof version === "number" && accepted.includes(version))
  ) {
    const supported = accepted.join(" and ");

    throw new TypeError(
      `${what} targets API ${String(version)}; this better-supabase supports ${supported}. Upgrade better-supabase or use a release built for API ${supported}.`,
    );
  }

  return value;
}

/**
 * Reads a `date` column or a date inside a timestamp as a `PlainDate`; `name`
 * labels the error for a missing value.
 */
export function plainDateOf(value: unknown, name = "date"): Temporal.PlainDate {
  if (typeof value !== "string" || value === "") {
    throw new TypeError(`${name} is not a date`);
  }

  return temporal().PlainDate.from(value.slice(0, 10));
}

/** Like `plainDateOf`, but `undefined` for a missing or empty value. */
export function optionalPlainDateOf(
  value: unknown,
): Temporal.PlainDate | undefined {
  return typeof value === "string" && value !== ""
    ? temporal().PlainDate.from(value.slice(0, 10))
    : undefined;
}

/**
 * One page of a list. `cursor` is the previous page's `next` cursor or last
 * item, in the shape each list documents.
 */
export interface CursorPageOptions<Cursor> {
  /** The most items to return. Each list documents its default and maximum. */
  readonly limit?: number;
  readonly cursor?: Cursor;
}

/** Reads `limit` and `cursor` from a list's options. */
export function pageOf<Cursor>(
  options: {
    readonly limit?: number | undefined;
    readonly cursor?: Cursor | undefined;
  } = {},
): { readonly limit: number | undefined; readonly cursor: Cursor | undefined } {
  return { limit: options.limit, cursor: options.cursor };
}

/**
 * The per-event results of a batched block function (`audit_event_many`,
 * `publish_webhook_events`, `send_notifications`), in the order of the events:
 * `{ [key]: value }` becomes `ok(then(value))` and `{ error }` a `DbError`
 * through the app's mappers. An event the reply leaves out is `unexpected`.
 */
export function batchResultsOf<T>(
  value: unknown,
  count: number,
  key: string,
  then: (value: unknown) => T,
  mappers: readonly ErrorMapper[] = [],
): readonly Result<T>[] {
  const rows = Array.isArray(value) ? value : [];

  return Array.from({ length: count }, (_, index): Result<T> => {
    const row: unknown = rows[index];

    if (isRecord(row) && isRecord(row["error"])) {
      return err(toBlockError(row["error"], mappers));
    }

    if (isRecord(row) && key in row) {
      return ok(then(row[key]));
    }

    return err(
      dbError("unexpected", `The batch reply has no result for event ${index}`),
    );
  });
}

/** `items` in consecutive chunks of at most `size`. */
export function chunksOf<T>(
  items: readonly T[],
  size: number,
): readonly (readonly T[])[] {
  const chunks: T[][] = [];

  for (let start = 0; start < items.length; start += size) {
    chunks.push(items.slice(start, start + size));
  }

  return chunks;
}

/**
 * Who made a change, for the state machine's history row: a portal visitor who
 * isn't an auth user, the request's IP address and user agent, or the user the
 * service role acts for.
 */
export interface TransitionActor {
  /** The user the service role acts for; a signed-in caller is kept instead. */
  readonly id?: string;
  readonly name?: string;
  readonly email?: string;
  /** An IPv4 or IPv6 address; anything else is refused. */
  readonly ip?: string;
  readonly userAgent?: string;
}
