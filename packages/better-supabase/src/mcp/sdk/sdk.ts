import type {
  AuthInfo,
  CallToolResult,
  Icon,
  InputRequiredResult,
  OAuthTokenVerifier,
  RegisteredTool,
  ScopeChallengeHandler,
  ServerContext as McpContext,
  StandardSchemaWithJSON,
  ToolAnnotations,
} from "@modelcontextprotocol/server";

import {
  bearerAuthChallengeResponse,
  OAuthError,
  verifyBearerToken,
} from "@modelcontextprotocol/server";

import type { AuthState } from "../../auth/resolve.ts";
import type { BetterSupabase } from "../../core/define.ts";
import type { AnyFunctions, AnyModels } from "../../schema/types.ts";
import type { GuardOptions } from "../../server/respond.ts";
import type {
  BetterServer,
  ServerContext,
  ServerOptions,
} from "../../server/server-types.ts";

import { delegationOf } from "../../auth/actor.ts";
import { flushEvents, resolveToken } from "../../server/adapter.ts";
import { withExtra } from "../../server/extra.ts";
import { guard } from "../../server/respond.ts";
import { createServer, extendServer } from "../../server/server.ts";
import {
  discovery,
  endpointPreflight,
  isMetadataRequest,
  metadataPreflight,
  originAllowed,
  withCors,
} from "../http.ts";
import { resourceMetadata } from "../resource-metadata.ts";

/** Where `serve` keeps the verified `AuthState` in `AuthInfo.extra`. */
export const MCP_AUTH_STATE_KEY = "betterSupabase";

type UserAuth<C, P> = Extract<AuthState<C, P>, { kind: "user" }>;

export interface McpAuthOptions
  extends ServerOptions, Omit<GuardOptions, "scopes"> {
  /**
   * The MCP endpoint's public URL, the RFC 9728 `resource`. Defaults to the
   * request URL without a trailing slash, and on Supabase Edge Functions to the
   * public `<origin>/functions/v1/<slug>`; pass it when a proxy rewrites the
   * host or path.
   */
  readonly resource?: string | ((request: Request) => string);
  /** Defaults to the project's Supabase Auth issuer. */
  readonly authorizationServers?: readonly string[];
  /**
   * Answers CORS preflights in `serve` and adds `Access-Control-*` headers for
   * the origins in `allowedOrigins`, so those browser MCP clients can call the
   * server. Defaults to true.
   */
  readonly cors?: boolean;
  /**
   * Origins besides the server's own that may call `serve`. A request with an
   * `Origin` that is neither answers 403 (DNS rebinding protection); one
   * without `Origin` passes.
   */
  readonly allowedOrigins?: readonly string[];
  /** Scopes published as `scopes_supported`; `offline_access` is never listed. */
  readonly advertisedScopes?: readonly string[];
  /**
   * Scopes a delegated token (an OAuth client) needs; one without them gets a
   * 403 `insufficient_scope` challenge. The user's own session is not limited.
   */
  readonly requiredScopes?: readonly string[];
  /** Published as `resource_documentation`. */
  readonly resourceDocumentation?: string;
  /**
   * `AuthInfo.clientId` for a token without a `client_id` or `azp` claim, such
   * as the user's own session. Defaults to `""`.
   */
  readonly clientId?: string;
  /**
   * Keeps the invocation alive for event sink sends a tool started, e.g.
   * `EdgeRuntime.waitUntil` or Next's `after`.
   */
  readonly waitUntil?: (promise: Promise<unknown>) => void;
}

/**
 * A fetch handler that takes verified auth, like the SDK's
 * `createMcpHandler(...)`.
 */
export interface McpFetchHandler {
  fetch(
    request: Request,
    options?: { readonly authInfo?: AuthInfo },
  ): Promise<Response>;
}

export interface BetterMcpAuth<
  M extends AnyModels = AnyModels,
  F extends AnyFunctions = AnyFunctions,
  E = unknown,
  C = unknown,
  P = unknown,
  B = unknown,
> extends BetterServer<M, F, E, C, P, B> {
  /**
   * An `OAuthTokenVerifier` for the SDK's bearer helpers; it verifies the token
   * locally.
   */
  readonly verifier: OAuthTokenVerifier;
  /** The RFC 9728 Protected Resource Metadata document. */
  metadata(request: Request): Response;
  /** Where the metadata is served, for `WWW-Authenticate` challenges. */
  metadataUrl(request: Request): string;
  /**
   * A fetch handler that serves the metadata, refuses callers without a valid
   * bearer token (401 or 403 with an RFC 9728 challenge), then calls
   * `handler.fetch(request, { authInfo })`.
   */
  serve(handler: McpFetchHandler): (request: Request) => Promise<Response>;
  /**
   * The caller's context: for a tool call from `ctx.http.authInfo`, and for a
   * `Request` or `Headers` from the `Authorization` bearer token, verified and
   * guarded as `serve` does. Without a valid token the context is anonymous.
   */
  contextOf(
    source: McpContext | Request | Headers,
  ): Promise<ServerContext<M, F, E, C, P, B>>;
}

/** What `withBetterSupabaseMcp` adds to the SDK's tool context. */
export interface BetterToolExtra<
  M extends AnyModels = AnyModels,
  F extends AnyFunctions = AnyFunctions,
  E = unknown,
  C = unknown,
  P = unknown,
  B = unknown,
> {
  /** Repositories bound to the verified caller, with RLS. */
  readonly db: ServerContext<M, F, E, C, P, B>["db"];
  readonly auth: AuthState<C, P>;
  /** The full server context: `db`, `auth`, `supabase` and the rest. */
  readonly bsb: ServerContext<M, F, E, C, P, B>;
}

export type BetterToolContext<
  M extends AnyModels = AnyModels,
  F extends AnyFunctions = AnyFunctions,
  E = unknown,
  C = unknown,
  P = unknown,
  B = unknown,
> = McpContext & BetterToolExtra<M, F, E, C, P, B>;

export interface BetterToolConfig<
  InputArgs extends StandardSchemaWithJSON | undefined,
  OutputArgs extends StandardSchemaWithJSON | undefined,
> {
  readonly title?: string;
  readonly description?: string;
  readonly inputSchema?: InputArgs;
  readonly outputSchema?: OutputArgs;
  readonly annotations?: ToolAnnotations;
  readonly icons?: Icon[];
  readonly scopeChallenge?: ScopeChallengeHandler;
  readonly _meta?: Record<string, unknown>;
  /**
   * Extra keys for wrappers registered in between, such as an authorization
   * library's `permission`.
   */
  readonly [key: string]: unknown;
}

type ToolReturn =
  | CallToolResult
  | InputRequiredResult
  | Promise<CallToolResult | InputRequiredResult>;

export type BetterToolCallback<
  InputArgs extends StandardSchemaWithJSON | undefined,
  Ctx,
> = InputArgs extends StandardSchemaWithJSON
  ? (
      args: StandardSchemaWithJSON.InferOutput<InputArgs>,
      ctx: Ctx,
    ) => ToolReturn
  : (ctx: Ctx) => ToolReturn;

/** An SDK server whose tool callbacks also get `db`, `auth` and `bsb`. */
export type BetterMcpServer<
  S,
  M extends AnyModels = AnyModels,
  F extends AnyFunctions = AnyFunctions,
  E = unknown,
  C = unknown,
  P = unknown,
  B = unknown,
> = Omit<S, "registerTool"> & {
  registerTool<
    OutputArgs extends StandardSchemaWithJSON | undefined = undefined,
    InputArgs extends StandardSchemaWithJSON | undefined = undefined,
  >(
    name: string,
    config: BetterToolConfig<InputArgs, OutputArgs>,
    cb: BetterToolCallback<InputArgs, BetterToolContext<M, F, E, C, P, B>>,
  ): RegisteredTool;
};

/**
 * The structural part of `McpServer` (or a wrapper of it) that
 * `withBetterSupabaseMcp` needs.
 */
export interface ToolRegistrar {
  registerTool(
    name: string,
    config: never,
    cb: (...params: never[]) => unknown,
  ): unknown;
}

function claimString(
  claims: Readonly<Record<string, unknown>>,
  key: string,
): string | undefined {
  const value = claims[key];

  return typeof value === "string" ? value : undefined;
}

const BEARER = /^bearer\s+(\S+)\s*$/i;

function bearerOf(header: string | null): string | undefined {
  return header === null ? undefined : BEARER.exec(header)?.[1];
}

function isUserState<C, P>(
  value: unknown,
  verified: WeakSet<object>,
): value is UserAuth<C, P> {
  return (
    typeof value === "object" &&
    value !== null &&
    verified.has(value) &&
    "kind" in value &&
    value.kind === "user"
  );
}

/**
 * Bearer auth for an MCP server built on the official SDK
 * (`@modelcontextprotocol/server` 2.3 or later). Verifies Supabase access
 * tokens locally, serves the RFC 9728 metadata, and binds repositories to the
 * caller. Pair it with `withBetterSupabaseMcp` and `createMcpHandler`.
 */
export function createMcpAuth<
  M extends AnyModels,
  D,
  F extends AnyFunctions,
  E,
  C = unknown,
  P = unknown,
  B = unknown,
>(
  betterSupabase: BetterSupabase<M, D, F, E, C, P, B>,
  options: McpAuthOptions = {},
): BetterMcpAuth<M, F, E, C, P, B> {
  const server = createServer(betterSupabase, options);
  /**
   * Auth states this instance verified and guarded; any other `AuthInfo.extra`
   * is ignored.
   */
  const verified = new WeakSet<object>();
  const allow = options.allow ?? ["user"];
  const scopes = options.requiredScopes ?? [];

  const advertised = (options.advertisedScopes ?? []).filter(
    (scope) => scope !== "offline_access",
  );

  const urls = discovery(options, () => server.env.url);
  const { metadataUrl } = urls;
  const cors = options.cors ?? true;
  const allowedOrigins = options.allowedOrigins ?? [];

  const metadata = (request: Request): Response =>
    resourceMetadata(request, {
      resource: urls.resource(request),
      authorizationServers: urls.authorizationServers(request),
      scopes: advertised,
      ...(options.resourceDocumentation === undefined
        ? {}
        : { resourceDocumentation: options.resourceDocumentation }),
    });

  const verifier: OAuthTokenVerifier = {
    async verifyAccessToken(token) {
      const auth = await resolveToken(server, token);

      if (auth.kind !== "user") {
        throw new OAuthError("invalid_token", "The access token is not valid");
      }

      const denied = guard(auth, allow, options.aal, scopes);

      if (denied) {
        throw new OAuthError(
          denied.kind === "unauthorized"
            ? "invalid_token"
            : "insufficient_scope",
          denied.message,
        );
      }

      verified.add(auth);
      const exp = auth.claims.exp;

      return {
        token,
        clientId:
          claimString(auth.claims, "client_id") ??
          claimString(auth.claims, "azp") ??
          options.clientId ??
          "",
        scopes: [...(delegationOf(auth.claims)?.scopes ?? [])],
        ...(auth.expiresAt === null
          ? typeof exp === "number"
            ? { expiresAt: exp }
            : {}
          : { expiresAt: auth.expiresAt }),
        extra: { [MCP_AUTH_STATE_KEY]: auth },
      };
    },
  };

  const anon: AuthState<C, P> = { kind: "none", reason: "none" };

  const tokenContext = async (
    token: string | undefined,
  ): Promise<ServerContext<M, F, E, C, P, B>> => {
    if (!token) {
      return server.contextFor(anon);
    }

    const auth = await resolveToken(server, token);

    const allowed =
      auth.kind === "user" &&
      guard(auth, allow, options.aal, scopes) === undefined;

    return server.contextFor(allowed ? auth : anon);
  };

  const contextOf = async (
    source: McpContext | Request | Headers,
  ): Promise<ServerContext<M, F, E, C, P, B>> => {
    if (source instanceof Request || source instanceof Headers) {
      const headers = source instanceof Request ? source.headers : source;

      return tokenContext(bearerOf(headers.get("authorization")));
    }

    const info = source.http?.authInfo;
    const state = info?.extra?.[MCP_AUTH_STATE_KEY];

    if (isUserState<C, P>(state, verified)) {
      return server.contextFor(state);
    }

    return tokenContext(info?.token);
  };

  const serve =
    (handler: McpFetchHandler) =>
    async (request: Request): Promise<Response> => {
      if (isMetadataRequest(request)) {
        return request.method === "OPTIONS"
          ? metadataPreflight()
          : metadata(request);
      }

      if (!originAllowed(request, urls.resource(request), allowedOrigins)) {
        return new Response("Origin not allowed", { status: 403 });
      }

      if (cors && request.method === "OPTIONS") {
        return endpointPreflight(request, allowedOrigins);
      }

      const response = await answer(handler, request);
      flushEvents(server, options.waitUntil);

      return cors ? withCors(response, request, allowedOrigins) : response;
    };

  const answer = async (
    handler: McpFetchHandler,
    request: Request,
  ): Promise<Response> => {
    const header = request.headers.get("authorization");

    if (!header && allow.includes("none")) {
      return handler.fetch(request);
    }

    const resourceMetadataUrl = metadataUrl(request);

    try {
      const authInfo = await verifyBearerToken(header, {
        verifier,
        resourceMetadataUrl,
      });

      return await handler.fetch(request, { authInfo });
    } catch (error) {
      if (!(error instanceof OAuthError)) {
        throw error;
      }

      return bearerAuthChallengeResponse(error, {
        resourceMetadataUrl,
        ...(scopes.length > 0 || advertised.length > 0
          ? { requiredScopes: [...new Set([...advertised, ...scopes])] }
          : {}),
      });
    }
  };

  return extendServer<BetterMcpAuth<M, F, E, C, P, B>>(server, {
    verifier,
    metadata,
    metadataUrl,
    serve,
    contextOf,
  });
}

/**
 * Wraps `server.registerTool` so every tool callback gets `db`, `auth` and
 * `bsb` for the caller on its context. Wrap after an authorization wrapper so
 * permissions are checked before the context is built.
 */
export function withBetterSupabaseMcp<
  S extends ToolRegistrar,
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C,
  P,
  B,
>(
  server: S,
  auth: Pick<BetterMcpAuth<M, F, E, C, P, B>, "contextOf">,
): BetterMcpServer<S, M, F, E, C, P> {
  const register = server.registerTool.bind(server);

  const registerTool = (
    name: string,
    config: BetterToolConfig<StandardSchemaWithJSON | undefined, undefined>,
    cb: (...params: unknown[]) => ToolReturn,
  ): unknown =>
    // SAFETY: the SDK calls tool callbacks as (args, ctx) or (ctx); the context is always last.
    (register as (name: string, config: unknown, cb: unknown) => unknown)(
      name,
      config,
      async (...params: unknown[]) => {
        // SAFETY: the SDK passes its ServerContext as the last argument.
        const ctx = params.at(-1) as McpContext;
        const bsb = await auth.contextOf(ctx);
        const extended = withExtra(ctx, { db: bsb.db, auth: bsb.auth, bsb });

        return cb(...params.slice(0, -1), extended);
      },
    );

  Object.defineProperty(server, "registerTool", {
    value: registerTool,
    configurable: true,
    writable: true,
  });

  // SAFETY: registerTool is replaced above with the wrapper BetterMcpServer describes.
  // oxlint-disable-next-line anti-slop/no-chained-type-assertions -- S's own registerTool type does not overlap the wrapper's; the property was replaced above.
  return server as unknown as BetterMcpServer<S, M, F, E, C, P>;
}
