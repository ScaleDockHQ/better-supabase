import type { AuthResolution } from "../auth/resolve.ts";
import type { AuthSession } from "../auth/view.ts";
import type { AnyFunctions, AnyModels } from "../schema/types.ts";
import type { AuthorizeOptions } from "../server/kit.ts";
import type {
  BetterServer,
  ContextOptions,
  ServerContext,
} from "../server/server-types.ts";
import type { NextOptions } from "./types.ts";

import { sessionCookieName } from "../auth/session.ts";
import { tenantOf, toSession } from "../auth/view.ts";
import { serverCore } from "../server/entries/core.ts";
import { authorizeCaller as authorizeAuth } from "../server/kit.ts";
import { incomingRequestAfterIo } from "./incoming-request.ts";
import { requestCache } from "./request-memo.ts";
import { verifyOption } from "./request-stats.ts";
import { taintObject, taintResolution } from "./taint.ts";

/** Actions and route handlers have no root params. */
export async function rootParam(
  getter: (() => Promise<string | undefined>) | undefined,
): Promise<string | undefined> {
  try {
    return await getter?.();
  } catch {
    return undefined;
  }
}

interface Incoming<C, P> {
  readonly request: Request;
  readonly resolution: AuthResolution<C, P>;
}

interface RequestScope<Ctx, C, P> {
  readonly box: () => {
    generation: number;
    committed: Incoming<C, P> | undefined;
  };
  readonly incomingAt: (generation: number) => Promise<Incoming<C, P>>;
  readonly incoming: () => Promise<Incoming<C, P>>;
  readonly current: (tenant?: string) => Promise<Ctx>;
  readonly tenantFor: (ctx: Ctx, view: AuthSession<C, P>) => string | undefined;
  readonly authorizeCaller: <I, X>(
    ctx: Ctx,
    checks: AuthorizeOptions<I, C, P, boolean, unknown, X>,
    input: I,
  ) => ReturnType<typeof authorizeAuth<I, C, P, X>>;
}

/**
 * Reads and actions on one adapter must share verification and tenant
 * resolution.
 */
export function requestScope<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C,
  P,
  B,
>(
  base: BetterServer<M, F, E, C, P, B>,
  options: NextOptions,
  tenantClaim: string,
  statsFor: (request: Request) => ContextOptions,
): RequestScope<ServerContext<M, F, E, C, P, B>, C, P> {
  type Ctx = ServerContext<M, F, E, C, P, B>;

  const core = serverCore(base);

  // A sign-in or sign-out bumps the generation and stores the committed
  // session. The next read misses once and answers from that session.
  const box = requestCache(
    (): { generation: number; committed: Incoming<C, P> | undefined } => ({
      generation: 0,
      committed: undefined,
    }),
  );

  const incomingAt = requestCache(
    async (_generation: number): Promise<Incoming<C, P>> => {
      const committed = box().committed;

      if (committed) {
        return committed;
      }

      const request = await incomingRequestAfterIo();

      const resolution = await base.resolve(request, {
        refresh: false,
        ...verifyOption(statsFor(request).stats),
      });

      await taintResolution(
        resolution,
        options.auth?.cookie?.name ?? sessionCookieName(base.env.url),
      );

      return { request, resolution };
    },
  );

  const incoming = (): Promise<Incoming<C, P>> => incomingAt(box().generation);
  const scopedTenants = new WeakMap<object, string>();

  const tenantFor = (ctx: Ctx, view: AuthSession<C, P>): string | undefined =>
    scopedTenants.get(ctx) ?? tenantOf(view, tenantClaim);

  /** `null` runs `NextOptions.tenant`; a string is the caller's explicit tenant. */
  const scopedAt = requestCache(
    async (explicit: string | null, _generation: number): Promise<Ctx> => {
      const { request, resolution } = await incoming();
      const stats = statsFor(request);

      const [tenant, support] = await Promise.all([
        explicit ??
          (options.tenant
            ? options.tenant(request, resolution.auth)
            : rootParam(options.rootParams?.tenant)),
        base.support.current(request, resolution.auth, stats.stats),
      ]);

      // Explicit and resolved tenants take the same checks.
      const ctx = core.context(
        resolution,
        request,
        support ? { ...stats, support } : stats,
        tenant,
      );

      taintObject(
        "better-supabase: the server context never goes to the client.",
        ctx,
      );

      if (tenant !== undefined) {
        scopedTenants.set(ctx, tenant);
      }

      return ctx;
    },
  );

  return {
    box,
    incomingAt,
    incoming,
    current: (tenant) => scopedAt(tenant ?? null, box().generation),
    tenantFor,
    authorizeCaller: (ctx, checks, input) =>
      authorizeAuth(
        ctx.auth,
        checks,
        input,
        tenantFor(ctx, toSession(ctx.auth)),
        base.authorizer,
        ctx,
      ),
  };
}
