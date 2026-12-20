import type { StandardSchemaV1 } from "@standard-schema/spec";
import type { NextRequest } from "next/server.js";

import type {
  AuthorizeOptions,
  AuthorizedContext,
  ResourceLoaderContext,
} from "../server/kit.ts";
import type { GuardOptions } from "../server/respond.ts";
import type { RouteInputSchemas, RouteProblemMapper } from "./typed-route.ts";
import type { PrivateCachedOptions } from "./types-cache.ts";
import type {
  AnyNextDefinition,
  NextResourceCtx,
  NextServerCtx,
} from "./types-definition.ts";

export interface RouteOptions<
  C = unknown,
  P = unknown,
  R extends boolean = boolean,
  Ref = unknown,
  X = ResourceLoaderContext<C, P>,
>
  extends GuardOptions, AuthorizeOptions<NextRequest, C, P, R, Ref, X> {
  /**
   * Refresh an expired session cookie in the route and send the new cookies
   * with its response. For routes the proxy's matcher skips; off by default
   * because the proxy refreshes everything it matches.
   */
  readonly refresh?: boolean;
}

/** A section's validated value, or `Fallback` without a schema. */
export type RouteSectionOutput<S, Fallback> = S extends StandardSchemaV1
  ? StandardSchemaV1.InferOutput<S>
  : Fallback;

/** What a typed route's handler gets first: its validated input and services. */
export interface TypedRouteInput<I extends RouteInputSchemas, Sv> {
  readonly params: RouteSectionOutput<
    I["params"],
    Record<string, string | string[]>
  >;
  readonly query: RouteSectionOutput<
    I["query"],
    Record<string, string | string[]>
  >;
  /** `undefined` without a `body` schema: the body is left unread. */
  readonly body: RouteSectionOutput<I["body"], undefined>;
  /** What `services` built for this request, or `undefined` without it. */
  readonly services: Sv;
  readonly request: NextRequest;
}

export interface TypedRouteOptions<
  I extends RouteInputSchemas,
  Sv,
  Ctx,
  C = unknown,
  P = unknown,
  R extends boolean = boolean,
  Ref = unknown,
  X = ResourceLoaderContext<C, P>,
> extends RouteOptions<C, P, R, Ref, X> {
  /**
   * Standard Schema validators for `params`, `query` and `body`. A request that
   * fails one answers `422` Problem Details with every issue, each path
   * starting with the section (`["query", "limit"]`); the handler never runs.
   */
  readonly input?: I;
  /**
   * Builds the request's services from its context after the caller passed
   * every check, such as `(ctx) => ({ invoices: invoicesService(ctx) })`.
   */
  readonly services?: (ctx: Ctx) => Sv;
  /**
   * Turns a typed domain error into the response: return a `DbError` (its kind
   * sets the status, `code` and `message` reach the Problem Details) or a whole
   * `Response`, or `undefined` for the default mapping. It sees the error of a
   * failed `Result` (bsb or better-result) and any non-`DbException` the
   * handler throws; an unmapped throw stays a `500`.
   */
  readonly problem?: RouteProblemMapper;
  /** Status for data responses, such as `201` for a create. Default: 200. */
  readonly status?: number;
}

export interface RequireOptions<
  C = unknown,
  P = unknown,
  R extends boolean = boolean,
  Ref = unknown,
  X = ResourceLoaderContext<C, P>,
>
  extends GuardOptions, AuthorizeOptions<undefined, C, P, R, Ref, X> {
  /** The active tenant, as for `bsb.context({ tenant })`. */
  readonly tenant?: string;
}

export interface ScopeOptions {
  /**
   * The active tenant, e.g. from route params, instead of `NextOptions.tenant`
   * (whose request has the incoming headers but no URL here). It goes where the
   * resolver's result goes, so it gets the same checks:
   * `membershipsExtension()` and `current_tenant_id()` only honor a tenant the
   * caller belongs to.
   */
  readonly tenant?: string;
}

/** A tenant record: what a resolver returns, and what `scope.tenant` is. */
export interface TenantRecord {
  readonly id: string;
}

export interface NextTenants {
  /** The kind a string `TenantRef` is read as. Defaults to `"id"`. */
  readonly by?: string;
  /** One resolver per kind; `id` needs none and reads the id as given. */
  readonly resolve: Readonly<
    Record<
      string,
      (value: string) => Promise<TenantRecord | null> | TenantRecord | null
    >
  >;
}

/**
 * Names a tenant: a string read as `NextTenants.by`, `{ id }`, or `{ <kind>:
 * string }` for a resolver kind.
 */
export type TenantRef = string | { readonly [kind: string]: string };

/** `PrivateCachedOptions` minus what the helpers fill in. */
export type ScopeCallOptions<T extends string = string> = Omit<
  PrivateCachedOptions<T>,
  "scope" | "tenant"
> & {
  /**
   * Start the permission check without waiting for it and gate `db` instead: a
   * read starts at once under RLS and settles after the check, so a cold call
   * costs one round trip. A refusal settles the read with a `forbidden`,
   * `not_found` or `unauthorized` error Result. Do not read `can` or `granted`
   * as proof before the first read settles.
   */
  readonly gate?: boolean;
};

export interface NextRootParams {
  /** `locale` from `next/root-params`. */
  readonly locale?: () => Promise<string | undefined>;
  /** `brand` from `next/root-params`. */
  readonly brand?: () => Promise<string | undefined>;
  /** `tenant` from `next/root-params`; `NextOptions.tenant` falls back to it. */
  readonly tenant?: () => Promise<string | undefined>;
}

/** Internal route and require method slice composed into `BetterNext`. */
export interface NextRouteMethods<Def extends AnyNextDefinition, Ref> {
  /** Route handler with auth, Result unwrapping and Problem Details errors. */
  route<Params = Record<string, string | string[]>, R extends boolean = false>(
    handler: (
      request: NextRequest,
      ctx: NextServerCtx<Def> &
        AuthorizedContext<Def["claims"], Def["principal"], R> & {
          readonly params: Params;
        },
    ) => unknown,
    options?: RouteOptions<
      Def["claims"],
      Def["principal"],
      R,
      Ref,
      NextResourceCtx<Def>
    >,
  ): (
    request: NextRequest,
    segment: { readonly params: Promise<Params> },
  ) => Promise<Response>;
  /**
   * A typed route handler: validated `params`, `query` and `body`, services
   * built per request and a `problem` mapper from domain errors to RFC 9457. A
   * returned better-result `Ok` answers with its value.
   *
   * ```ts
   * export const POST = bsb.route(
   *   {
   *     input: {
   *       params: v.object({ organizationId: v.string() }),
   *       body: InvoiceInput,
   *     },
   *     services: (ctx) => ({ invoices: invoicesService(ctx) }),
   *     problem: (error) =>
   *       error instanceof InvoiceLockedError
   *         ? dbError("conflict", error.message, {
   *             code: "INVOICE_LOCKED",
   *           })
   *         : undefined,
   *     status: 201,
   *   },
   *   ({ params, body, services }) =>
   *     services.invoices.create(params.organizationId, body),
   * );
   * ```
   */
  route<
    Params = Record<string, string | string[]>,
    R extends boolean = false,
    const I extends RouteInputSchemas = Record<never, never>,
    Sv = undefined,
  >(
    options: TypedRouteOptions<
      I,
      Sv,
      NextServerCtx<Def> &
        AuthorizedContext<Def["claims"], Def["principal"], R> & {
          readonly params: Params;
        },
      Def["claims"],
      Def["principal"],
      R,
      Ref,
      NextResourceCtx<Def>
    >,
    handler: (
      input: TypedRouteInput<I, Sv>,
      ctx: NextServerCtx<Def> &
        AuthorizedContext<Def["claims"], Def["principal"], R> & {
          readonly params: Params;
        },
    ) => unknown,
  ): (
    request: NextRequest,
    segment: { readonly params: Promise<Params> },
  ) => Promise<Response>;
  /**
   * For Server Components: the caller's context, or the Next.js interrupt for a
   * refused caller. `unauthorized` calls `unauthorized()`, `forbidden` calls
   * `forbidden()` (both need `experimental.authInterrupts`, else `notFound()`),
   * and `not_found` calls `notFound()`.
   *
   * ```ts
   * const { db, tenant } = await bsb.require({
   *   requireTenant: true,
   *   roles: ["admin"],
   * });
   * ```
   */
  require<R extends boolean = false>(
    options?: RequireOptions<
      Def["claims"],
      Def["principal"],
      R,
      Ref,
      NextResourceCtx<Def>
    >,
  ): Promise<
    NextServerCtx<Def> & AuthorizedContext<Def["claims"], Def["principal"], R>
  >;
}
