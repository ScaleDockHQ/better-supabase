import type { NextRequest } from "next/server.js";

import type { TypedRouteParts } from "./typed-route.ts";

/** A route handler with the handler-first signature of `bsb.route`. */
type PlainRoute = (
  handler: (request: NextRequest, ctx: never) => unknown,
  options?: never,
) => (
  request: NextRequest,
  segment: { readonly params: Promise<unknown> },
) => Promise<Response>;

type TypedRouteModule = typeof import("./typed-route.ts");

let typedRouteModule: Promise<TypedRouteModule> | undefined;

/**
 * The typed path loads on the first request of an options-first route, so the
 * proxy and the routes that pass a handler first never carry it.
 */
function loadTypedRoute(): Promise<TypedRouteModule> {
  typedRouteModule ??= import("./typed-route.ts").catch((cause: unknown) => {
    // A failed load rejects this request; the next one retries.
    typedRouteModule = undefined;

    throw cause;
  });

  return typedRouteModule;
}

/**
 * `bsb.route` with both forms, told apart by the first argument: a handler
 * first, or the typed options first (`input`, `services`, `problem`).
 */
export function routeOverloads(
  plain: PlainRoute,
  rethrow: (cause: unknown) => void,
): (first: unknown, second?: unknown) => ReturnType<PlainRoute> {
  return (first, second) => {
    if (typeof first === "function") {
      // SAFETY: a function first is the handler-first form: a handler and its
      // options.
      return plain(first as never, second as never);
    }

    // SAFETY: anything else is the options-first form: options and a handler.
    const { input, services, problem, ...guardOptions } =
      first as TypedRouteParts;

    // SAFETY: the options-first form's second argument is its handler.
    const handler = second as (input: never, ctx: never) => unknown;

    // SAFETY: the guard options are the route options without the typed parts.
    return plain(
      async (request: NextRequest, ctx: { readonly params: unknown }) =>
        (await loadTypedRoute()).runTypedRoute(
          request,
          ctx,
          { input, services, problem },
          handler,
          rethrow,
        ),
      guardOptions as never,
    );
  };
}
