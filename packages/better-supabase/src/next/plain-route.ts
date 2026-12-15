import type { NextRequest } from "next/server.js";

import type { CookieWrite } from "../auth/session.ts";
import type { DbError } from "../core/errors.ts";
import type { DbStats } from "../core/stats.ts";

import { err } from "../core/result.ts";
import { withExtra } from "../server/extra.ts";
import { writeContextCookies } from "./action-effects.ts";
import { rethrowNextControlFlow } from "./control-flow.ts";

/** The part of a request context the route handler needs. */
interface RouteContext {
  stats(): DbStats;
  cookies(): readonly CookieWrite[];
}

/** What `plainRouteOf` reads from `createNext`. */
export interface PlainRouteDeps<Ctx extends RouteContext, O> {
  /** Runs `run` as the request's caller: `handle(server, request, ...)`. */
  readonly handle: (
    request: NextRequest,
    run: (ctx: Ctx) => unknown,
    options: O & {
      readonly instance: string;
      readonly rethrow: (cause: unknown) => void;
    },
  ) => Promise<Response>;
  /** The caller checks of the route's options, or the refusal. */
  readonly authorize: (
    ctx: Ctx,
    options: O,
    request: NextRequest,
  ) => Promise<object | DbError>;
  /** The stats header, when the collector is on. */
  readonly statsHeader?:
    | { readonly name: string; readonly value: (stats: DbStats) => string }
    | undefined;
}

/**
 * The handler-first `bsb.route`: authorizes the caller, runs the handler with
 * the params, writes the context's cookies before Next's control flow, and adds
 * the stats header.
 */
export function plainRouteOf<Ctx extends RouteContext, O extends object>(
  deps: PlainRouteDeps<Ctx, O>,
): (
  handler: (request: NextRequest, ctx: never) => unknown,
  options?: O,
) => (
  request: NextRequest,
  segment: { readonly params: Promise<unknown> },
) => Promise<Response> {
  return (handler, routeOptions) => async (request, segment) => {
    // SAFETY: every route option is optional, so `{}` is a valid options value.
    const options = routeOptions ?? ({} as O);
    let current: Ctx | undefined;
    let response: Response;

    try {
      response = await deps.handle(
        request,
        async (ctx) => {
          current = ctx;

          const [params, caller] = await Promise.all([
            segment.params,
            deps.authorize(ctx, options, request),
          ]);

          if ("kind" in caller) {
            return err(caller);
          }

          // SAFETY: requireTenant refused a missing tenant.
          return handler(
            request,
            withExtra(ctx, { ...caller, params }) as never,
          );
        },
        {
          ...options,
          instance: request.nextUrl.pathname,
          // redirect(), notFound() and dynamic-rendering bailouts are Next's to handle.
          rethrow: rethrowNextControlFlow,
        },
      );
    } catch (cause) {
      // Next builds the redirect response itself and adds the jar's cookies to it.
      if (current) {
        await writeContextCookies(current);
      }

      throw cause;
    }

    if (deps.statsHeader && current) {
      try {
        response.headers.set(
          deps.statsHeader.name,
          deps.statsHeader.value(current.stats()),
        );
      } catch {
        // A handler returned a Response with immutable headers.
      }
    }

    return response;
  };
}
