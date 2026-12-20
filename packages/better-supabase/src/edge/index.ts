import { bufferRequest, pipeline, seedContext } from "@supabase/middleware";
import { withCors } from "@supabase/middleware/cors";

import type { AuthSession } from "../auth/view.ts";
import type { EdgeHandler } from "../bridges/edge.ts";
import type {
  AnyAuthorizer,
  AuthzVersionCache,
  PermissionRef,
} from "../core/authorizer.ts";
import type { BetterSupabase } from "../core/define.ts";
import type { AnyFunctions, AnyModels } from "../schema/types.ts";
import type { CorsOptions } from "../server/cors.ts";
import type {
  BlockRequireOptions,
  ResourceLoaderContext,
} from "../server/kit.ts";
import type { ResourceMap } from "../server/resources.ts";
import type { MiddlewareOptions } from "../server/respond.ts";
import type {
  BetterServer,
  ServerContext,
  ServerOptions,
} from "../server/server-types.ts";
import type { RouteMatch } from "./routes.ts";

import { toEdge } from "../bridges/edge.ts";
import { dbError } from "../core/errors.ts";
import { problemResponse } from "../core/problem.ts";
import { err } from "../core/result.ts";
import { adapterBase } from "../server/adapter-base.ts";
import { withFlush, unexpectedResponse } from "../server/adapter.ts";
import { withBetterSupabase } from "../server/composite.ts";
import { corsConfig, SUPABASE_CORS_HEADERS } from "../server/cors.ts";
import { withExtra } from "../server/extra.ts";
import { EVERY_CALLER } from "../server/framework.ts";
import { requireCaller } from "../server/kit.ts";
import { resourceRouter } from "../server/resources.ts";
import { respond } from "../server/respond.ts";
import { createServer, extendServer } from "../server/server.ts";
import { compileRoutes, matchRoute } from "./routes.ts";

export type { GuardOptions, MiddlewareOptions } from "../server/respond.ts";

export { toEdge } from "../bridges/edge.ts";

export type { EdgeExecutionContext, EdgeHandler } from "../bridges/edge.ts";

export type {
  ActionParams,
  ResourceAction,
  ResourceContext,
  ResourceHooks,
  ResourceRouteOptions,
} from "../server/resource-types.ts";

export { defineAction } from "../server/resource-execute.ts";

export type { ResourceMap } from "../server/resources.ts";

export type { BlockRequireOptions } from "../server/kit.ts";

export { defineFunction } from "./function.ts";

export type {
  ContractOf,
  FunctionContract,
  FunctionDefinition,
  TypedFunction,
} from "./function.ts";

export interface EdgeOptions extends ServerOptions {
  /** Answer preflights and add CORS headers. `true` uses Supabase's defaults. */
  readonly cors?: boolean | CorsOptions;
  /**
   * Include error details in problem responses. Defaults to `NODE_ENV ===
   * 'development'`.
   */
  readonly exposeErrors?: boolean;
  /**
   * Keeps the invocation alive for event sink sends a handler started, e.g.
   * `EdgeRuntime.waitUntil` on Supabase. On Workers the `ctx` the runtime
   * passes to `fetch` is used when this is unset.
   */
  readonly waitUntil?: (promise: Promise<unknown>) => void;
}

export interface ResourcesOptions extends MiddlewareOptions {
  /** Path before the resources, e.g. `/api` (Supabase: `/<function-name>`). */
  readonly basePath?: string;
}

type ParamNames<K extends string> =
  K extends `${string}:${infer Name}/${infer Rest}`
    ? Name | ParamNames<Rest>
    : K extends `${string}:${infer Name}`
      ? Name
      : never;

/**
 * The params a route key declares: one per `:name` segment, and `*` for a final
 * wildcard. `RouteParams<"GET /orgs/:org/files/*">` is `{ org: string; "*":
 * string }`.
 */
export type RouteParams<K extends string> = {
  readonly [
    N in ParamNames<K> | (K extends `${string}/*` ? "*" : never)
  ]: string;
};

/** A route handler: the request, the caller's context and the path params. */
export type EdgeRouteHandler<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C = unknown,
  P = unknown,
  Params = Readonly<Record<string, string>>,
  B = unknown,
> = (
  request: Request,
  ctx: ServerContext<M, F, E, C, P, B> & {
    readonly params: Params;
    readonly session: AuthSession<C, P>;
    readonly tenant: string | undefined;
  },
) => unknown;

/**
 * A route with its own guard: `allow`, `aal`, `scopes`, `requireTenant`,
 * `authorize`.
 */
export interface EdgeRoute<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C = unknown,
  P = unknown,
  Params = Readonly<Record<string, string>>,
  B = unknown,
  Ref = unknown,
> extends BlockRequireOptions<
  C,
  P,
  boolean,
  Ref,
  ServerContext<M, F, E, C, P, B> & ResourceLoaderContext<C, P>
> {
  readonly handler: EdgeRouteHandler<M, F, E, C, P, Params, B>;
}

/**
 * Routes by `"METHOD /path"` (or `"/path"` for every method). `:name` segments
 * are params, a final `*` matches the rest of the path.
 */
export type EdgeRoutes<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C = unknown,
  P = unknown,
  B = unknown,
  Ref = unknown,
> = Readonly<
  Record<
    string,
    | EdgeRouteHandler<M, F, E, C, P, Readonly<Record<string, string>>, B>
    | EdgeRoute<M, F, E, C, P, Readonly<Record<string, string>>, B, Ref>
  >
>;

export interface BetterEdge<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C = unknown,
  P = unknown,
  Ref = string,
  B = unknown,
  V extends AuthzVersionCache = AuthzVersionCache,
> extends BetterServer<M, F, E, C, P, B, V> {
  /**
   * A fetch handler (`Deno.serve`, Workers `fetch`) running as the caller.
   * `Result`s become JSON or Problem Details; `undefined` becomes 204.
   */
  handler(
    fn: (request: Request, ctx: ServerContext<M, F, E, C, P, B>) => unknown,
    options?: MiddlewareOptions,
  ): EdgeHandler;
  /**
   * A router: each route runs as the caller, behind the shared guard in
   * `options` and its own. An unknown path answers 404 and a known path with
   * another method 405, both before auth resolves. `ctx.params` is typed from
   * the key: `"GET /customers/:id"` gets `params.id`.
   *
   * ```ts
   * Deno.serve(
   *   bsb.routes(
   *     {
   *       "GET /customers": (req, ctx) => ctx.db.customers.list(),
   *       "GET /customers/:id": (req, ctx) =>
   *         ctx.db.customers.find(ctx.params.id),
   *       "POST /invites": {
   *         requireTenant: true,
   *         handler: (req, ctx) => invite(req, ctx),
   *       },
   *     },
   *     { basePath: "/api" },
   *   ),
   * );
   * ```
   */
  routes<K extends string>(
    routes: {
      readonly [Key in K]:
        | EdgeRouteHandler<M, F, E, C, P, RouteParams<Key>, B>
        | EdgeRoute<M, F, E, C, P, RouteParams<Key>, B, Ref>;
    },
    options?: ResourcesOptions,
  ): EdgeHandler;
  /**
   * REST resources matching the API model, e.g. `Deno.serve(bsb.resources({
   * customers: true }))`: collection, item and action paths. An unknown path
   * answers 404 before auth resolves.
   */
  resources(
    map: ResourceMap<M, Ref, ServerContext<M, F, E, C, P, B>["db"]>,
    options?: ResourcesOptions,
  ): EdgeHandler;
}

/** Fetch-handler integration for Supabase Edge Functions, Deno, Bun and Workers. */
export function createEdge<
  M extends AnyModels,
  D,
  F extends AnyFunctions,
  E,
  C = unknown,
  P = unknown,
  A extends AnyAuthorizer<V> | undefined = undefined,
  B = unknown,
  V extends AuthzVersionCache = AuthzVersionCache,
>(
  betterSupabase: BetterSupabase<M, D, F, E, C, P, B>,
  options: EdgeOptions & {
    readonly authorizer?: A;
    readonly versions?: V;
  } = {},
): BetterEdge<M, F, E, C, P, PermissionRef<A>, B, V> {
  const server = createServer(betterSupabase, options);
  const { expose } = adapterBase(server, options);

  const cors: CorsOptions | undefined =
    options.cors === true
      ? {}
      : options.cors === false
        ? undefined
        : options.cors;

  const withCorsConfig = cors ? corsConfig(cors) : undefined;

  const serve = <Match = undefined>(
    run: (
      request: Request,
      ctx: ServerContext<M, F, E, C, P, B>,
      tenant: string | undefined,
      matched: Match,
    ) => unknown,
    handlerOptions: MiddlewareOptions,
    /**
     * Matches before auth resolves, returning a Response (404/405) or the
     * match.
     */
    match?: (request: Request) => Match | Response,
  ): EdgeHandler => {
    const MATCHED = Symbol("edge.matched");

    const authorized = pipeline(
      [withBetterSupabase(server, { ...handlerOptions, expose })],
      async (request, ctx) => {
        const instance = new URL(request.url).pathname;

        // SAFETY: `routed` seeds `MATCHED` whenever `match` is provided.
        const matched = (ctx as { readonly [MATCHED]?: Match })[
          MATCHED
        ] as Match;

        try {
          return await respond(
            () => run(request, ctx.bsb, ctx.tenant, matched),
            { instance, expose },
          );
        } catch (cause) {
          return unexpectedResponse(cause, { instance, expose });
        }
      },
    );

    const routed: EdgeHandler = (request, env) => {
      if (match) {
        const matched = match(request);

        if (matched instanceof Response) {
          return Promise.resolve(matched);
        }

        return authorized(request.body ? bufferRequest(request) : request, {
          ...seedContext(env),
          [MATCHED]: matched,
        });
      }

      return authorized(
        request.body ? bufferRequest(request) : request,
        seedContext(env),
      );
    };

    const answer: EdgeHandler = withCorsConfig
      ? toEdge(
          [withCors(withCorsConfig)],
          (request, _ctx, executionContext, env) =>
            routed(request, env, executionContext),
        )
      : routed;

    return async (request, env, executionContext) =>
      withFlush(
        server,
        options.waitUntil ?? executionContext?.waitUntil.bind(executionContext),
        () => answer(request, env, executionContext),
      );
  };

  return extendServer<BetterEdge<M, F, E, C, P, PermissionRef<A>, B, V>>(
    server,
    {
      handler(fn, handlerOptions = {}) {
        return serve(fn, handlerOptions);
      },

      routes(routes, routesOptions = {}) {
        const base = (routesOptions.basePath ?? "").replace(/\/$/, "");
        const compiled = compileRoutes<M, F, E, C, P, B>(routes);
        const { allow, aal, scopes, ...middlewareOptions } = routesOptions;

        const shared = {
          ...(allow === undefined ? {} : { allow }),
          ...(aal === undefined ? {} : { aal }),
          ...(scopes === undefined ? {} : { scopes }),
        };

        const find = (
          request: Request,
        ): RouteMatch<M, F, E, C, P, B> | Response => {
          const { pathname } = new URL(request.url);

          const path =
            base === ""
              ? pathname
              : pathname === base || pathname.startsWith(`${base}/`)
                ? pathname.slice(base.length) || "/"
                : undefined;

          const found =
            path === undefined
              ? undefined
              : matchRoute(compiled, request.method, path);

          if (found === undefined || found === "none") {
            return problemResponse(
              dbError("not_found", `No route for ${pathname}`),
              { instance: pathname },
            );
          }

          if (!("route" in found)) {
            return Response.json(
              {
                type: "about:blank",
                title: "Method Not Allowed",
                status: 405,
                detail: `${request.method} is not allowed on ${pathname}`,
                instance: pathname,
              },
              {
                status: 405,
                headers: {
                  allow: found.join(", "),
                  "content-type": "application/problem+json",
                },
              },
            );
          }

          return found;
        };

        return serve(
          async (request, ctx, tenant, found) => {
            const { route, params } = found;

            const caller = await requireCaller(
              ctx.auth,
              { ...shared, ...route.options },
              tenant,
              server.authorizer,
              ctx,
              request.method,
            );

            if ("kind" in caller) {
              return err(caller);
            }

            return route.handler(
              request,
              withExtra(ctx, {
                // SAFETY: matchRoute sets every `:name` segment of the route's
                // key, and `*` for a final wildcard: the params its handler names.
                params: params as never,
                session: caller.session,
                tenant,
              }),
            );
          },
          { ...middlewareOptions, allow: EVERY_CALLER },
          find,
        );
      },

      resources(map, resourcesOptions = {}) {
        const { basePath, ...middlewareOptions } = resourcesOptions;

        const router = resourceRouter(betterSupabase, map, {
          ...(basePath === undefined ? {} : { basePath }),
          ...(server.authorizer === undefined
            ? {}
            : { authorizer: server.authorizer }),
        });

        return serve<Exclude<ReturnType<typeof router.match>, Response>>(
          (request, ctx, _tenant, route) =>
            route.handler.serve(request, ctx.db, route.segments, {
              instance: route.instance,
              expose,
            }),
          middlewareOptions,
          (request) => router.match(request),
        );
      },
    },
  );
}

export { type CorsOptions, corsConfig, SUPABASE_CORS_HEADERS };
