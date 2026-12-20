import type { StandardSchemaV1 } from "@standard-schema/spec";

import type {
  BlockArgsOf,
  BlockDataOf,
  BlockMethodName,
} from "../blocks/block-method.ts";
import type { DbError } from "../core/errors.ts";
import type { IdempotencyClaims } from "../core/idempotent-write.ts";
import type { AnyFunctions, AnyModels } from "../schema/types.ts";
import type {
  ActionInput,
  ActionParsed,
  ActionResult,
  AuthorizeOptions,
  AuthorizedContext,
  ResourceLoaderContext,
  Unwrapped,
} from "../server/kit.ts";
import type { GuardOptions } from "../server/respond.ts";
import type { ServerContext } from "../server/server-types.ts";
import type { ActionPermissionScope } from "./action-permission.ts";
import type {
  AnyNextDefinition,
  NextResourceCtx,
  NextServerCtx,
} from "./types-definition.ts";

/**
 * App-wide settings of every `bsb.action` (ADR 1256). `Ex` is what `envelope`
 * adds to each outcome.
 */
export interface NextActions<Ex = unknown> {
  /**
   * Fields merged into every outcome, success or error, after the action's own
   * `result`: a translated `message`, `fieldErrors` or a `code`. The actions'
   * return type carries them as `ActionResult<O> & Ex`.
   */
  readonly envelope?: (outcome: ActionResult<unknown>) => Ex | Promise<Ex>;
  /**
   * Runs before each action's own `guard`, for rules every action shares (a
   * read-only support session, a suspended brand). Return an error to refuse.
   */
  readonly guard?: (
    tenant: string | undefined,
    ctx: Parameters<NonNullable<ActionOptions<undefined>["guard"]>>[1],
  ) => DbError | undefined | Promise<DbError | undefined>;
  /**
   * Turns what a handler returned into a settled outcome, for a result type the
   * library does not know (a `better-result` `Result`). Return `undefined` to
   * leave the value to the default handling.
   */
  readonly from?: (
    value: unknown,
  ) =>
    | { readonly ok: true; readonly data: unknown }
    | { readonly ok: false; readonly error: DbError }
    | undefined;
  /**
   * Where actions with `idempotent` claim their submit keys:
   * `createIdempotency(...)` from `better-supabase/blocks/queue` over the
   * idempotency block. Without it, `idempotent` has no effect.
   */
  readonly idempotency?: IdempotencyClaims;
}

/** A schema for the leading arguments of an action (`ActionOptions.bound`). */
export type BoundSchema = StandardSchemaV1<readonly unknown[]>;

/** The validated bound arguments, or an empty tuple without `bound`. */
export type BoundOutput<Bd> = Bd extends BoundSchema
  ? StandardSchemaV1.InferOutput<Bd>
  : readonly [];

/** The arguments of the returned action: bound ones first, then the input. */
export type BoundOptions<
  Bd,
  S extends StandardSchemaV1 | undefined,
> = Bd extends BoundSchema
  ? [...StandardSchemaV1.InferInput<Bd>, ActionInput<S>]
  : [input: ActionInput<S>];

/**
 * Turns the data of a successful action into the shape the caller gets, for
 * example a row into a view model. It runs after the cache tags in
 * `invalidates` are dropped; a thrown `DbException` becomes the action's
 * error.
 */
export type ActionMapper<D, O> = (data: D) => O | Promise<O>;

export interface ActionOptions<
  S extends StandardSchemaV1 | undefined,
  C = unknown,
  P = unknown,
  R extends boolean = boolean,
  Ref = unknown,
  X = ResourceLoaderContext<C, P>,
  Bd extends BoundSchema | undefined = undefined,
>
  extends GuardOptions, AuthorizeOptions<ActionParsed<S>, C, P, R, Ref, X> {
  /** Validates the input (plain object or `FormData`) with any Standard Schema. */
  readonly input?: S;
  /**
   * The active tenant for the action's context, from the validated input,
   * instead of `NextOptions.tenant`. It is checked the same way: the
   * `membershipsExtension()` plugin and `current_tenant_id()` only honor a
   * tenant the caller belongs to.
   */
  readonly tenant?: (
    input: ActionParsed<S>,
    bound: BoundOutput<Bd>,
  ) => string | undefined;
  /**
   * A schema for the leading arguments an action takes through `.bind(null,
   * ...)`, for example `v.tuple([v.string()])` for a bound organization id.
   * They are validated before `tenant` runs, and `tenant(input, bound)` and the
   * action body (`fn(input, ctx, bound)`) read the validated tuple.
   */
  readonly bound?: Bd;
  /**
   * The permission to check for this call, from the validated input, for an
   * action whose gate depends on what it touches (a draft needs `write`, a sent
   * invoice `approve`). It runs after validation and `tenant`, and wins over
   * `permission`. A resolver that throws or returns nothing refuses the call
   * with `code: "PERMISSION_UNRESOLVED"`; a thrown `DbException` refuses with
   * its error.
   */
  readonly permissionFor?: (
    input: ActionParsed<S>,
    scope: ActionPermissionScope<BoundOutput<Bd>, X>,
  ) => Ref | Promise<Ref>;
  /**
   * Runs after authentication and the permission check, before the action body.
   * Return an error to refuse the call; the body never runs. `tenant` is what
   * `tenant(input)` returned.
   */
  readonly guard?: (
    tenant: string | undefined,
    ctx: Pick<
      ServerContext<AnyModels, AnyFunctions, unknown, C, P>,
      "auth" | "resolution" | "supabase"
    >,
  ) => DbError | undefined | Promise<DbError | undefined>;
  /**
   * Maps the `ActionResult` before it returns, for example to translate errors
   * or to answer in the app's own shape. It may be async.
   */
  readonly result?: (
    outcome: ActionResult<unknown>,
  ) => ActionResult<unknown> | Promise<ActionResult<unknown>>;
  /**
   * Tables a successful call changes: drops the cache entries `bsb.tags` tagged
   * with them, such as `reads.deals.board.tables`.
   */
  readonly invalidates?: readonly string[];
  /**
   * Cache tags a successful call expires, computed from the tenant, the
   * validated input and the data the action returned. Declare a tag once as a
   * function of the tenant and use it here and in `bsb.tenant(..., { tags })`.
   */
  readonly tags?: (scope: {
    readonly tenant: string | undefined;
    readonly input: ActionParsed<S>;
    readonly data: unknown;
  }) => readonly string[];
  /**
   * Calls `refresh()` from `next/cache` after a successful call, so the client
   * router shows the write without each caller doing it.
   */
  readonly refresh?: boolean;
  /**
   * Runs the action at most once per submit key (`$idempotencyKey` in the form
   * data or input), under this name: a form `useOffline` replays, or a double
   * submit, gets the first call's data back instead of writing twice. Needs
   * `NextActions.idempotency`. The name keeps one action's keys apart from
   * another's.
   */
  readonly idempotent?: string;
  /**
   * Drops every `bsb.cached()` entry of the caller after a successful call
   * (`bsb.evictSession`), which also re-renders the caller's page. Use it for a
   * write that changes what other domains read, such as a membership, role or
   * profile change; prefer `tags` when the write reaches one domain.
   */
  readonly evictSession?: boolean;
}

/**
 * How `blockAction` calls the method: without `args` it passes the validated
 * input as the only argument, so `args` is required when the method takes
 * anything else.
 */
export type BlockActionParams<S, A, Ctx> = [ActionParsed<S>] extends A
  ? { readonly args?: (input: ActionParsed<S>, ctx: Ctx) => A }
  : { readonly args: (input: ActionParsed<S>, ctx: Ctx) => A };

/** Internal action method slice composed into `BetterNext`. */
export interface NextActionMethods<Def extends AnyNextDefinition, Ref, Ex> {
  /**
   * Server action returning a serializable `ActionResult`.
   *
   * ```ts
   * export const invite = bsb.action(
   *   { input: Invite, requireTenant: true, roles: ["admin"] },
   *   async (input, { db, tenant }) =>
   *     db.invitations.create({ ...input, organizationId: tenant }),
   * );
   * ```
   */
  action<
    S extends StandardSchemaV1 | undefined,
    T,
    R extends boolean = false,
    Bd extends BoundSchema | undefined = undefined,
    O = Unwrapped<Awaited<T>>,
  >(
    options: ActionOptions<
      S,
      Def["claims"],
      Def["principal"],
      R,
      Ref,
      NextResourceCtx<Def>,
      Bd
    >,
    fn: (
      input: ActionParsed<S>,
      ctx: NextServerCtx<Def> &
        AuthorizedContext<Def["claims"], Def["principal"], R>,
      bound: BoundOutput<Bd>,
    ) => Promise<T> | T,
    map?: ActionMapper<Unwrapped<Awaited<T>>, O>,
  ): (...args: BoundOptions<Bd, S>) => Promise<ActionResult<O> & Ex>;
  /**
   * A server action that calls one block method as the caller, with the same
   * guard, validation and authorize checks as `action`. `map` shapes the data
   * it answers with, after `tags` saw the method's own data.
   *
   * ```ts
   * export const issueInvoice = bsb.blockAction(
   *   ({ db }) => db.invoices,
   *   "issue",
   *   {
   *     input: v.object({ invoiceId: v.pipe(v.string(), v.uuid()) }),
   *     permission: permissions.invoices.write,
   *     args: ({ invoiceId }) => [invoiceId],
   *   },
   *   (invoice) => ({ id: invoice.id }),
   * );
   * ```
   */
  // `K` stays unconstrained by `Cl`: checking a constraint that names `Cl`
  // fixes `Cl` before a destructuring `client` callback is inferred.
  blockAction<
    Cl extends object,
    const K extends string,
    S extends StandardSchemaV1 | undefined = undefined,
    R extends boolean = false,
    O = BlockDataOf<Cl, K & BlockMethodName<Cl>>,
  >(
    client: (ctx: NextServerCtx<Def>) => Cl,
    method: K & BlockMethodName<Cl>,
    options: ActionOptions<
      S,
      Def["claims"],
      Def["principal"],
      R,
      Ref,
      NextResourceCtx<Def>
    > &
      BlockActionParams<
        S,
        BlockArgsOf<Cl, K & BlockMethodName<Cl>>,
        NextServerCtx<Def> &
          AuthorizedContext<Def["claims"], Def["principal"], R>
      >,
    map?: ActionMapper<BlockDataOf<Cl, K & BlockMethodName<Cl>>, O>,
  ): (input: ActionInput<S>) => Promise<ActionResult<O> & Ex>;
}
