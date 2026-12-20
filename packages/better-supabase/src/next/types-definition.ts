import type { AuthSession } from "../auth/view.ts";
import type { AnyFunctions, AnyModels } from "../schema/types.ts";
import type { ResourceLoaderContext } from "../server/kit.ts";
import type { ServerContext } from "../server/server-types.ts";

/**
 * Internal consolidated type bag for the 7 schema/auth/runtime generic
 * parameters threaded across `BetterNext` and `ContextualNext`.
 */
export interface NextDefinition<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C,
  P,
  B,
  D,
> {
  readonly models: M;
  readonly functions: F;
  readonly env: E;
  readonly claims: C;
  readonly principal: P;
  readonly blocks: B;
  readonly db: D;
}

/**
 * Upper bound for internal helper interfaces parameterized by a
 * `NextDefinition`.
 */
export type AnyNextDefinition = NextDefinition<
  AnyModels,
  AnyFunctions,
  unknown,
  unknown,
  unknown,
  unknown,
  unknown
>;

/** `ServerContext` unpacked from a consolidated `NextDefinition`. */
export type NextServerCtx<Def extends AnyNextDefinition> = ServerContext<
  Def["models"],
  Def["functions"],
  Def["env"],
  Def["claims"],
  Def["principal"],
  Def["blocks"],
  Def["db"]
>;

/** `CachedContext` unpacked from a consolidated `NextDefinition`. */
export type NextCachedCtx<Def extends AnyNextDefinition> =
  NextServerCtx<Def> & {
    readonly session: AuthSession<Def["claims"], Def["principal"]>;
  };

/** `NextResource` unpacked from a consolidated `NextDefinition`. */
export type NextResourceCtx<Def extends AnyNextDefinition> = ServerContext<
  Def["models"],
  Def["functions"],
  Def["env"],
  Def["claims"],
  Def["principal"],
  Def["blocks"]
> &
  ResourceLoaderContext<Def["claims"], Def["principal"]>;
