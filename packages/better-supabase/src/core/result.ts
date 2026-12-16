import type { DbError, DbErrorKind, DbErrorOf, RawDbError } from "./errors.ts";

import {
  DbException,
  dbError,
  dbErrorOf,
  isDbError,
  mapDbError,
} from "./errors.ts";

/**
 * Turns a `DbError` into the error `.orThrow()` throws; set with
 * `betterSupabase.mapError()`.
 */
export type ThrowMapper = (error: DbError) => unknown;

const throwMappers = new WeakMap<AsyncResult<unknown>, ThrowMapper>();

function inherit<T>(
  from: AsyncResult<unknown>,
  next: AsyncResult<T>,
): AsyncResult<T> {
  const mapper = throwMappers.get(from);

  if (mapper) {
    throwMappers.set(next, mapper);
  }

  return next;
}

/** Marks `result` so its `.orThrow()` throws `mapper(error)`; returns it. */
export function withErrorMapper<T>(
  result: AsyncResult<T>,
  mapper: ThrowMapper,
): AsyncResult<T> {
  throwMappers.set(result, mapper);

  return result;
}

export type Ok<T> = {
  readonly ok: true;
  readonly data: T;
  readonly error: null;
};

export type Err<E = DbError> = {
  readonly ok: false;
  readonly data: null;
  readonly error: E;
};

export type Result<T, E = DbError> = Ok<T> | Err<E>;

export function ok<T>(data: T): Ok<T> {
  return { ok: true, data, error: null };
}

export function err<E = DbError>(error: E): Err<E> {
  return { ok: false, data: null, error };
}

/**
 * A lazy-free `PromiseLike<Result<T>>` with helpers. `await` gives the
 * `Result`; `.orThrow()` gives the data or throws a `DbException`.
 */
export class AsyncResult<T> implements PromiseLike<Result<T>> {
  readonly #promise: Promise<Result<T>>;

  constructor(promise: Promise<Result<T>>) {
    this.#promise = promise.catch((cause: unknown) => err(toDbError(cause)));
  }

  static from<T>(run: () => Promise<Result<T>>): AsyncResult<T> {
    return new AsyncResult(
      new Promise((resolve) => {
        resolve(run());
      }),
    );
  }

  static ok<T>(data: T): AsyncResult<T> {
    return new AsyncResult(Promise.resolve(ok(data)));
  }

  static err<T = never>(error: DbError): AsyncResult<T> {
    return new AsyncResult<T>(Promise.resolve(err(error)));
  }

  // oxlint-disable-next-line unicorn/no-thenable -- `await` on an AsyncResult yields its Result by design
  then<R1 = Result<T>, R2 = never>(
    onfulfilled?: ((value: Result<T>) => R1 | PromiseLike<R1>) | null,
    onrejected?: ((reason: unknown) => R2 | PromiseLike<R2>) | null,
  ): Promise<R1 | R2> {
    return this.#promise.then(onfulfilled, onrejected);
  }

  /**
   * Resolves with the data, or rejects with a `DbException`. Pass `factory` to
   * throw your own error instead, e.g. an HTTP error for your framework;
   * without it, the mapper from `betterSupabase.mapError()` applies when one is
   * set.
   */
  async orThrow(factory?: (error: DbError) => unknown): Promise<T> {
    const result = await this.#promise;

    if (result.ok) {
      return result.data;
    }

    const mapper = factory ?? throwMappers.get(this);
    throw mapper ? mapper(result.error) : new DbException(result.error);
  }

  /**
   * Resolves with the data, `null` for a `not_found` error (a `get` that
   * matched no row), and throws any other error as `.orThrow()` does.
   */
  async orNull(factory?: (error: DbError) => unknown): Promise<T | null> {
    const result = await this.#promise;

    if (result.ok) {
      return result.data;
    }

    if (result.error.kind === "not_found") {
      return null;
    }

    const mapper = factory ?? throwMappers.get(this);
    throw mapper ? mapper(result.error) : new DbException(result.error);
  }

  /**
   * Resolves with the data, or `fallback` for a `not_found` error. Other errors
   * throw.
   */
  async or<F>(
    fallback: F,
    factory?: (error: DbError) => unknown,
  ): Promise<T | F> {
    const data = await this.orNull(factory);

    return data ?? fallback;
  }

  /** Resolves with the data, or `fallback` when the result is an error. */
  async unwrapOr<F>(fallback: F): Promise<T | F> {
    const result = await this.#promise;

    return result.ok ? result.data : fallback;
  }

  map<U>(fn: (data: T) => U): AsyncResult<U> {
    return inherit(
      this,
      new AsyncResult(
        this.#promise.then((result) =>
          result.ok ? ok(fn(result.data)) : result,
        ),
      ),
    );
  }

  mapError(fn: (error: DbError) => DbError): AsyncResult<T> {
    return inherit(
      this,
      new AsyncResult(
        this.#promise.then((result) =>
          result.ok ? result : err(fn(result.error)),
        ),
      ),
    );
  }

  andThen<U>(fn: (data: T) => PromiseLike<Result<U>>): AsyncResult<U> {
    return inherit(
      this,
      new AsyncResult(
        this.#promise.then((result) => (result.ok ? fn(result.data) : result)),
      ),
    );
  }
}

/**
 * What `toBetterResult` returns: the `status`/`value`/`error` fields every
 * better-result value has.
 */
export type BetterResultValue<T, E> =
  | { readonly status: "ok"; readonly value: T }
  | { readonly status: "error"; readonly error: E };

/** The part of better-result's `Result` namespace `toBetterResult` calls. */
export interface BetterResultApi<T, E> {
  ok(value: NoInfer<T>): unknown;
  err(error: NoInfer<E>): unknown;
}

/** The value type of a better-result `Result` type. */
export type BetterResultOk<R> = R extends {
  readonly status: "ok";
  readonly value: infer T;
}
  ? T
  : never;

/** The error type of a better-result `Result` type. */
export type BetterResultErr<R> = R extends {
  readonly status: "error";
  readonly error: infer E;
}
  ? E
  : never;

/**
 * Builds a better-result value with the `Result` namespace you pass, so
 * better-result stays your dependency. Errors go through `mapError`, or, for a
 * result from a `db` of `betterSupabase.mapError(fn)`, through `fn` (typed
 * `unknown`).
 *
 * The value is typed as better-result's `Result<T, E>` when the call has one as
 * its expected type (an annotation or a function's return type) or as its type
 * argument. That type is checked against the row type and `mapError`. Without
 * one, it is a `BetterResultValue<T, E>`.
 *
 * ```ts
 * import { Result } from "better-result";
 * const customer: Result<Customer, AppError> = toBetterResult(
 *   await db.customers.get(id),
 *   Result,
 *   toAppError,
 * );
 * ```
 */
export function toBetterResult<
  R extends BetterResultValue<unknown, unknown> = never,
>(
  result: Result<BetterResultOk<R>>,
  api: BetterResultApi<BetterResultOk<R>, BetterResultErr<R>>,
  mapError: (error: DbError) => BetterResultErr<R>,
): R;
export function toBetterResult<
  R extends BetterResultValue<unknown, unknown> = never,
>(
  result: Result<BetterResultOk<R>> &
    (DbError extends BetterResultErr<R> ? unknown : never),
  api: BetterResultApi<BetterResultOk<R>, DbError>,
): R;
export function toBetterResult<
  R extends BetterResultValue<unknown, unknown> = never,
>(
  result: AsyncResult<BetterResultOk<R>>,
  api: BetterResultApi<BetterResultOk<R>, BetterResultErr<R>>,
  mapError: (error: DbError) => BetterResultErr<R>,
): Promise<R>;
export function toBetterResult<
  R extends BetterResultValue<unknown, unknown> = never,
>(
  result: AsyncResult<BetterResultOk<R>> &
    (unknown extends BetterResultErr<R> ? unknown : never),
  api: BetterResultApi<BetterResultOk<R>, unknown>,
): Promise<R>;
export function toBetterResult<T, E>(
  result: Result<T>,
  api: BetterResultApi<T, E>,
  mapError: (error: DbError) => E,
): BetterResultValue<T, E>;
export function toBetterResult<T>(
  result: Result<T>,
  api: BetterResultApi<T, DbError>,
): BetterResultValue<T, DbError>;
export function toBetterResult<T, E>(
  result: AsyncResult<T>,
  api: BetterResultApi<T, E>,
  mapError: (error: DbError) => E,
): Promise<BetterResultValue<T, E>>;
export function toBetterResult<T>(
  result: AsyncResult<T>,
  api: BetterResultApi<T, unknown>,
): Promise<BetterResultValue<T, unknown>>;
export function toBetterResult(
  result: Result<unknown> | AsyncResult<unknown>,
  api: BetterResultApi<unknown, unknown>,
  mapError?: ThrowMapper,
): unknown {
  const build = (settled: Result<unknown>, mapper?: ThrowMapper): unknown =>
    settled.ok
      ? api.ok(settled.data)
      : api.err(mapper ? mapper(settled.error) : settled.error);

  if (result instanceof AsyncResult) {
    const mapper = mapError ?? throwMappers.get(result);

    return result.then((settled) => build(settled, mapper));
  }

  return build(result, mapError);
}

/** What an error class or factory gets for one `DbError` of kind `K`. */
export interface DbErrorInput<K extends DbErrorKind = DbErrorKind> {
  readonly message: string;
  readonly error: DbErrorOf<K>;
}

/**
 * An error class for one `DbError` kind. better-result's `class NotFound
 * extends TaggedError("NotFound")<{ message: string; error: DbError }> {}`
 * fits, as does any class whose constructor takes `{ message, error }`.
 */
export type DbErrorClass<K extends DbErrorKind = DbErrorKind> = new (
  props: DbErrorInput<K>,
) => unknown;

/**
 * A factory for one `DbError` kind, for an error class whose constructor takes
 * another shape: `({ message, error }) => new NotFoundError(message,
 * error.hint)`. Write it as an arrow function or a method; a value with a
 * `prototype`, such as a class or a `function` declaration, is called with
 * `new`.
 */
export type DbErrorFactory<K extends DbErrorKind = DbErrorKind> = (
  input: DbErrorInput<K>,
) => unknown;

/** An error class or an error factory for one `DbError` kind. */
export type DbErrorTarget<K extends DbErrorKind = DbErrorKind> =
  | DbErrorClass<K>
  | DbErrorFactory<K>;

/**
 * Error classes or factories by `DbError` kind; kinds left out use the
 * fallback.
 */
export type DbErrorClasses = { readonly [K in DbErrorKind]?: DbErrorTarget<K> };

/** The error a class or factory produces: its instance or its return type. */
export type DbErrorTargetResult<C> = C extends abstract new (
  ...args: never[]
) => infer I
  ? I
  : C extends (...args: never[]) => infer R
    ? R
    : never;

/** The error a `DbError` of kind `K` becomes. */
export type MappedDbError<
  M extends DbErrorClasses,
  F extends DbErrorTarget,
  K extends DbErrorKind = DbErrorKind,
> = K extends keyof M
  ? undefined extends M[K]
    ? DbErrorTargetResult<F>
    : DbErrorTargetResult<M[K]>
  : DbErrorTargetResult<F>;

/**
 * One error rule: an error `when` accepts becomes what `to` builds, ahead of
 * the by-kind targets. `to` is an error class or a factory. Use it for what the
 * kind alone does not tell, such as an upper-case `hint` that names a business
 * rule, or a SQLSTATE like `55000`.
 */
export interface DbErrorRule<C extends DbErrorTarget = DbErrorTarget> {
  readonly when: (error: DbError) => boolean;
  readonly to: C;
}

/**
 * A class or factory that builds `E` from a `DbError` of any kind, the shape of
 * a rule's `to`. Its input does not depend on `E`, so `E` is inferred from a
 * factory's return type as well as from a class.
 */
export type DbErrorTargetFor<E> =
  | (new (props: DbErrorInput) => E)
  | ((input: DbErrorInput) => E);

/** The errors the rule targets in `C` produce. */
export type RuleErrors<C extends DbErrorTarget> = DbErrorTargetResult<C>;

/**
 * Converts results with a fixed `Result` namespace and error mapping. Like
 * `toBetterResult`, the value is typed as better-result's `Result<T, E>` when
 * the call has one as its expected type, and `E` must accept every error the
 * mapping returns.
 */
export interface BetterResultErrors<
  M extends DbErrorClasses,
  F extends DbErrorTarget,
  Rules extends DbErrorTarget = never,
> {
  <R extends BetterResultValue<unknown, unknown> = never>(
    result: Result<BetterResultOk<R>> &
      (MappedDbError<M, F> | RuleErrors<Rules> extends BetterResultErr<R>
        ? unknown
        : never),
  ): R;
  <R extends BetterResultValue<unknown, unknown> = never>(
    result: AsyncResult<BetterResultOk<R>> &
      (MappedDbError<M, F> | RuleErrors<Rules> extends BetterResultErr<R>
        ? unknown
        : never),
  ): Promise<R>;
  <T>(
    result: Result<T>,
  ): BetterResultValue<T, MappedDbError<M, F> | RuleErrors<Rules>>;
  <T>(
    result: AsyncResult<T>,
  ): Promise<BetterResultValue<T, MappedDbError<M, F> | RuleErrors<Rules>>>;
  /** The error instance for one `DbError`, typed by its kind. */
  map<E extends DbError>(
    error: E,
  ): MappedDbError<M, F, E["kind"]> | RuleErrors<Rules>;
}

/**
 * Builds one error: a target with a `prototype` (a class, or a `function`
 * declaration, which `new` handles too when it returns an object) is called
 * with `new`, an arrow function or a method is called.
 */
function buildError(target: DbErrorTarget, input: DbErrorInput): unknown {
  if (Object.hasOwn(target, "prototype")) {
    // SAFETY: a function with its own prototype is constructible.
    return new (target as DbErrorClass)(input);
  }

  // SAFETY: an arrow function or a method has no prototype and is only callable.
  return (target as DbErrorFactory)(input);
}

/**
 * A typed mapping from `DbError` kinds to error classes, usually better-result
 * `TaggedError` classes, bound to better-result's `Result` namespace. Kinds
 * without a class use `fallback`. Each instance gets the error's `message` and
 * the `DbError` itself as `error`. Any class, the fallback or a rule's `to` can
 * be a factory instead, for an error class with another constructor shape; the
 * error union is then the factories' return types:
 *
 * ```ts
 * const toResult = defineBetterResultErrors(
 *   Result,
 *   {
 *     not_found: ({ message, error }) =>
 *       new NotFoundError(message, error.hint),
 *   },
 *   ({ message, error }) => new UnexpectedError(message, error.code),
 * );
 * ```
 *
 * ```ts
 * import { Result, TaggedError } from "better-result";
 * class NotFound extends TaggedError("NotFound")<{
 *   message: string;
 *   error: DbError;
 * }> {}
 * class DbFailure extends TaggedError("DbFailure")<{
 *   message: string;
 *   error: DbError;
 * }> {}
 * const toResult = defineBetterResultErrors(
 *   Result,
 *   { not_found: NotFound },
 *   DbFailure,
 * );
 * const customer: Result<Customer, NotFound | DbFailure> = await toResult(
 *   db.customers.get(id),
 * );
 * ```
 *
 * `options.rules` run first, in order, for what the kind alone does not tell:
 *
 * ```ts
 * const toResult = defineBetterResultErrors(Result, {}, DbFailure, {
 *   rules: [
 *     {
 *       when: (e) => e.code === "55000" || e.code === "PT409",
 *       to: Conflict,
 *     },
 *     { when: (e) => /^[A-Z][A-Z0-9_]+$/.test(e.hint ?? ""), to: Invalid },
 *   ],
 * });
 * ```
 */
export function defineBetterResultErrors<
  const M extends DbErrorClasses,
  F extends DbErrorTarget,
  RuleError = never,
>(
  api: BetterResultApi<unknown, unknown>,
  classes: M,
  fallback: F,
  options?: {
    readonly rules?: readonly DbErrorRule<DbErrorTargetFor<RuleError>>[];
  },
): BetterResultErrors<M, F, DbErrorTargetFor<RuleError>>;
/**
 * The same with rules that build errors of different types: each rule adds its
 * class's instance or its factory's return type to the error type. A rule whose
 * `to` is a factory types its `when` parameter here, `(e: DbError) => ...`.
 */
export function defineBetterResultErrors<
  const M extends DbErrorClasses,
  F extends DbErrorTarget,
  const RuleErrors extends readonly unknown[],
>(
  api: BetterResultApi<unknown, unknown>,
  classes: M,
  fallback: F,
  options: {
    readonly rules: {
      readonly [I in keyof RuleErrors]: DbErrorRule<
        DbErrorTargetFor<RuleErrors[I]>
      >;
    };
  },
): BetterResultErrors<M, F, DbErrorTargetFor<RuleErrors[number]>>;
export function defineBetterResultErrors(
  api: BetterResultApi<unknown, unknown>,
  classes: DbErrorClasses,
  fallback: DbErrorTarget,
  options?: { readonly rules?: readonly DbErrorRule[] },
): BetterResultErrors<DbErrorClasses, DbErrorTarget, DbErrorTarget> {
  const rules: readonly DbErrorRule[] = options?.rules ?? [];

  const map = (error: DbError): unknown => {
    const rule = rules.find((candidate) => candidate.when(error));

    // SAFETY: classes[kind] is the target for that kind, so it takes this error.
    const target =
      rule?.to ?? ((classes[error.kind] ?? fallback) as DbErrorTarget);

    return buildError(target, { message: error.message, error });
  };

  const convert = (result: Result<unknown> | AsyncResult<unknown>): unknown =>
    result instanceof AsyncResult
      ? toBetterResult(result, api, map)
      : toBetterResult(result, api, map);

  // SAFETY: convert implements every call signature; map returns the class for the error's kind.
  return Object.assign(convert, { map }) as BetterResultErrors<
    DbErrorClasses,
    DbErrorTarget,
    DbErrorTarget
  >;
}

/**
 * Converts a better-result value back into a `Result`, by its `status` field,
 * so it works across better-result versions. A `DbError`, or an error whose
 * `cause` is one, is kept; others go through `mapError` (default `toDbError`).
 */
export function fromBetterResult<T>(
  result: BetterResultValue<T, unknown>,
  mapError: (error: unknown) => DbError = toDbError,
): Result<T> {
  switch (result.status) {
    case "ok": {
      return ok(result.value);
    }

    case "error": {
      return err(dbErrorOf(result.error) ?? mapError(result.error));
    }

    default: {
      const never: never = result;
      throw new TypeError(
        `better-supabase: fromBetterResult() expects a better-result value, got ${String(never)}`,
      );
    }
  }
}

function isRawDbError(value: unknown): value is RawDbError {
  if (
    typeof value !== "object" ||
    value === null ||
    (value instanceof Error && value.name !== "PostgrestError")
  ) {
    return false;
  }

  return (
    "code" in value &&
    typeof value.code === "string" &&
    (!("message" in value) ||
      value.message === undefined ||
      typeof value.message === "string")
  );
}

export function toDbError(cause: unknown): DbError {
  if (cause instanceof DbException) {
    return cause.error;
  }

  if (isDbError(cause)) {
    return cause;
  }

  if (isRawDbError(cause)) {
    return mapDbError(cause);
  }

  if (cause instanceof Error && cause.name === "AbortError") {
    return dbError("aborted", cause.message || "The operation was aborted");
  }

  const message = cause instanceof Error ? cause.message : String(cause);

  return dbError("unexpected", message);
}
