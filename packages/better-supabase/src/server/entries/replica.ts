import type { SingleKeyEntry } from "@supabase/middleware";

import { defineMiddleware } from "@supabase/middleware";

import type { AnyFunctions, AnyModels } from "../../schema/types.ts";
import type { ReplicaState } from "../replicas.ts";
import type { ServerContext } from "../server-types.ts";
import type { ServerCore } from "./core.ts";

import { withPrimaryPin } from "../replicas.ts";

/**
 * Entry contributing `ctx.replica`, where `ctx.db` reads go when a read URL is
 * configured (`undefined` without one). On the way out it sets the
 * `__Host-bsb-primary-until` cookie after a write, so the caller's next reads
 * see it.
 */
export function withReplica<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C,
  P,
  B,
>(
  core: ServerCore<M, F, E, C, P, B>,
): SingleKeyEntry<
  "replica",
  { readonly bsb: ServerContext<M, F, E, C, P, B> },
  ReplicaState | undefined
> {
  return defineMiddleware<
    "replica",
    undefined,
    { readonly bsb: ServerContext<M, F, E, C, P, B> },
    ReplicaState | undefined
  >({
    key: "replica",
    run: () =>
      // The seam needs no await: it only edits the response on the way out.
      // oxlint-disable-next-line typescript/require-await -- an async generator is the response-seam shape `defineMiddleware` takes.
      async function* run(_request, ctx) {
        const { replica } = ctx.bsb;
        const response = yield { replica };

        return withPrimaryPin(response, ctx.bsb.replica, core.pinMs);
      },
  })();
}
