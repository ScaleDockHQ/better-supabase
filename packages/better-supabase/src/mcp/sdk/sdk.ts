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
import type { AuthorizationEnforcement } from "../../core/authorizer.ts";
import type { DecisionEvent, DecisionSink } from "../../core/decision.ts";
import type { BetterSupabase } from "../../core/define.ts";
import type { DbError } from "../../core/errors.ts";
import type { OperationTable } from "../../core/operations.ts";
import type { AnyFunctions, AnyModels } from "../../schema/types.ts";
import type { GuardOptions } from "../../server/respond.ts";
import type {
  BetterServer,
  ServerContext,
  ServerOptions,
} from "../../server/server-types.ts";
import type {
  ApprovalCall,
  ApprovalRequest,
  McpApprovalOptions,
} from "../approval.ts";
import type { ToolResult } from "../protocol.ts";

import { delegationOf } from "../../auth/actor.ts";
import {
  authorizationActorOf,
  decisionKey,
  emitDecision,
} from "../../core/decision.ts";
import { flushEvents, resolveToken } from "../../server/adapter.ts";
import { withExtra } from "../../server/extra.ts";
import { guard } from "../../server/respond.ts";
import { createServer, extendServer } from "../../server/server.ts";
import { approvalElicitor, pendingApproval, resumeError } from "../approval.ts";
import {
  discovery,
  endpointPreflight,
  isMetadataRequest,
  metadataPreflight,
  refuseForeign,
  withCors,
} from "../http.ts";
import { isObject, META_CAPABILITIES } from "../json-rpc.ts";
import {
  checkTool,
  contextOf as requestContextOf,
  permittedTools,
  toolPermission,
  undelegatedTool,
} from "../permissions.ts";
import { problemResult } from "../protocol.ts";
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
  /**
   * Hostnames the `Host` header may name in `serve`, without the port (DNS
   * rebinding protection). List the production, preview and local hosts.
   * Defaults to any.
   */
  readonly allowedHosts?: readonly string[];
  /**
   * How a client resumes a call that needs an approval: the header that carries
   * the approval id, and `elicitation` to answer MCP 2026-07-28 clients with a
   * URL elicitation and a signed `requestState`. Leave the SDK's own
   * `requestState.verify` hook unset with `elicitation`.
   */
  readonly approval?: McpApprovalOptions;
  /**
   * The authorization provider's operations. A tool's `mcp.tool.<name>` entry
   * replaces its `permission`, as in `createMcp`.
   */
  readonly operations?: OperationTable;
  /**
   * Receives a decision event for every call of a tool registered through
   * `withBetterSupabaseMcp`. It only observes; a throw is dropped.
   */
  readonly onDecision?: DecisionSink;
  /** Include internal error messages in refusals. Defaults to false. */
  readonly exposeErrors?: boolean;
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
  /**
   * Decides one tool call as `createMcp` does and reports it to `onDecision`:
   * the agent's delegation (`act.tools`), then the permission through
   * `authorizer`. Returns the caller's context, or the result to answer with.
   */
  decide(
    tool: GatedTool,
    args: unknown,
    ctx: McpContext,
  ): Promise<ToolVerdict<ServerContext<M, F, E, C, P, B>>>;
  /** Which of `tools` the caller may see in `tools/list`, in order. */
  visible(
    tools: readonly GatedTool[],
    ctx: McpContext,
  ): Promise<readonly boolean[]>;
  /** `McpAuthOptions.operations`. */
  readonly operations?: OperationTable;
}

/** A tool as `decide` and `visible` check it. */
export interface GatedTool {
  readonly info: {
    readonly name: string;
    readonly annotations?: ToolAnnotations;
  };
  /** The permission to check; `undefined` for a public tool. */
  readonly permission?: unknown;
  readonly enforcement?: AuthorizationEnforcement;
  /**
   * `true` when the wrapped server already checks permissions, so only the
   * agent's delegation is decided here.
   */
  readonly delegationOnly?: boolean;
}

export type ToolVerdict<Ctx> =
  | { readonly allowed: true; readonly context: Ctx }
  | { readonly allowed: false; readonly result: ToolResult | ApprovalRequest };

export interface BetterMcpServerOptions {
  /**
   * Who decides a tool's `permission`: `authorizer` (the default) for the
   * `authorizer` of `createMcpAuth`, or `server` when the wrapped server is an
   * authorization library's wrapper that reads `permission` from the config and
   * decides itself.
   */
  readonly permissions?: "authorizer" | "server";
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
   * Checked by the authorizer on every call, with the tool as the resource
   * (`mcp_tool`); callers it denies don't see the tool. Required: `null` is an
   * explicit decision that every caller may run it, and a tool without the key
   * throws when it is registered.
   */
  readonly permission: unknown;
  /**
   * What the authorizer sees as `context.enforcement`: `rls` when the callback
   * writes only through `ctx.db`, `definer` when it calls a `security definer`
   * function or the admin client.
   */
  readonly enforcement?: AuthorizationEnforcement;
  /** The provider operation the tool checks, in place of `mcp.tool.<name>`. */
  readonly operation?: string;
  /** Extra keys for wrappers registered in between. */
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

  const elicitor =
    options.approval?.elicitation === undefined
      ? undefined
      : approvalElicitor(options.approval.elicitation);

  const refusal = (error: DbError): ToolResult =>
    problemResult(error, { expose: options.exposeErrors === true });

  const approvalHeader = options.approval?.header;

  /** The endpoint a `requestState` is minted for. */
  const audienceOf = (ctx: McpContext): string => {
    if (ctx.http?.req) {
      return urls.resource(ctx.http.req);
    }

    return typeof options.resource === "string" ? options.resource : "";
  };

  const decide: BetterMcpAuth<M, F, E, C, P, B>["decide"] = async (
    tool,
    args,
    ctx,
  ) => {
    const { name } = tool.info;
    const base = await contextOf(ctx);
    const caller = requestContextOf(base.db);

    const report = (
      outcome: DecisionEvent["outcome"],
      reason?: string,
    ): void => {
      emitDecision(options.onDecision, {
        principal: caller?.actor?.id,
        actor: authorizationActorOf(caller?.claims),
        permission: decisionKey(server.authorizer, tool.permission),
        outcome,
        ...(reason === undefined ? {} : { reason }),
        tool: name,
        ...(typeof caller?.requestId === "string"
          ? { requestId: caller.requestId }
          : {}),
      });
    };

    const undelegated = undelegatedTool(caller, name);

    if (undelegated) {
      report("denied", undelegated.message);

      return { allowed: false, result: refusal(undelegated) };
    }

    if (tool.delegationOnly === true) {
      return { allowed: true, context: base };
    }

    const held: ApprovalCall = {
      tool: name,
      args,
      resource: audienceOf(ctx),
      context: caller,
    };

    const resumed = await elicitor?.resume(
      held,
      ctx.mcpReq.requestState(),
      ctx.mcpReq.inputResponses,
    );

    if (resumed?.kind === "refused" || resumed?.kind === "declined") {
      const error = resumeError(resumed.kind, name);
      report("denied", error.message);

      return { allowed: false, result: refusal(error) };
    }

    const approval =
      resumed?.kind === "resume"
        ? resumed.approval
        : approvalHeader && ctx.http?.req?.headers.get(approvalHeader);

    const context = approval
      ? server.contextFor(base.auth, { approval })
      : base;

    const checked = await checkTool(server.authorizer, tool, args, context.db);

    if (checked.ok) {
      report("granted");

      return { allowed: true, context };
    }

    const result = refusal(checked.error);
    const pending = pendingApproval(name, result);

    report(
      checked.error.code === "APPROVAL_REQUIRED"
        ? "approval-required"
        : "denied",
      checked.error.message,
    );

    const envelope: unknown = ctx.mcpReq.envelope;

    const asked = pending
      ? await elicitor?.request(
          held,
          pending,
          isObject(envelope) ? envelope[META_CAPABILITIES] : undefined,
        )
      : undefined;

    return { allowed: false, result: asked ?? result };
  };

  const visible: BetterMcpAuth<M, F, E, C, P, B>["visible"] = async (
    tools,
    ctx,
  ) => {
    const caller = requestContextOf((await contextOf(ctx)).db);

    const permitted = await permittedTools(
      server.authorizer,
      tools.map((tool) => ({
        name: tool.info.name,
        info: tool.info,
        ...(tool.delegationOnly === true || tool.permission === undefined
          ? {}
          : { permission: tool.permission }),
      })),
      caller,
    );

    return tools.map(
      (tool, index) =>
        permitted[index] === true &&
        undelegatedTool(caller, tool.info.name) === undefined,
    );
  };

  const serve =
    (handler: McpFetchHandler) =>
    async (request: Request): Promise<Response> => {
      if (isMetadataRequest(request)) {
        return request.method === "OPTIONS"
          ? metadataPreflight()
          : metadata(request);
      }

      const foreign = refuseForeign(request, urls, {
        allowedOrigins,
        allowedHosts: options.allowedHosts,
      });

      if (foreign) {
        return foreign;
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
    decide,
    visible,
    ...(options.operations === undefined
      ? {}
      : { operations: options.operations }),
  });
}

/** The part of an SDK server whose request handlers take middleware. */
interface MiddlewareHost {
  use(
    method: string,
    middleware: (
      request: unknown,
      ctx: McpContext,
      next: (request: unknown, ctx: McpContext) => Promise<unknown>,
    ) => Promise<unknown>,
  ): unknown;
}

/**
 * The server's middleware hook, from SDK 2.5 on. An earlier SDK has none, so
 * its `tools/list` is not filtered; every call is still decided.
 */
function middlewareHost(server: object): MiddlewareHost | undefined {
  const inner: unknown = "server" in server ? server.server : undefined;

  if (
    typeof inner !== "object" ||
    inner === null ||
    !("use" in inner) ||
    typeof inner.use !== "function"
  ) {
    return undefined;
  }

  // SAFETY: `use` is a function on the SDK's `Server`, whose signature this states.
  return inner as MiddlewareHost;
}

/** Drops the tools the caller may not use from a `tools/list` result. */
async function visibleResult(
  result: unknown,
  gates: ReadonlyMap<string, GatedTool>,
  visible: (tools: readonly GatedTool[]) => Promise<readonly boolean[]>,
): Promise<unknown> {
  if (!isObject(result) || !Array.isArray(result["tools"])) {
    return result;
  }

  const tools: readonly unknown[] = result["tools"];

  const known = tools.flatMap((tool) => {
    const name = isObject(tool) ? tool["name"] : undefined;
    const gate = typeof name === "string" ? gates.get(name) : undefined;

    // A tool registered around the wrapper has no permission to check.
    return gate ? [{ tool, gate }] : [];
  });

  const shown = await visible(known.map(({ gate }) => gate));

  return {
    ...result,
    tools: known.filter((_, index) => shown[index]).map(({ tool }) => tool),
  };
}

/**
 * Wraps `server.registerTool` so every tool declares a `permission`, each call
 * is decided by the authorizer and the agent's delegation before the callback
 * runs, and the callback gets `db`, `auth` and `bsb` for the caller on its
 * context. `tools/list` shows a caller only the tools they may call; a tool
 * registered on the unwrapped server is not listed.
 *
 * When an authorization library already wraps the server, wrap it first and
 * pass `permissions: "server"`, so the library decides the permission.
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
  auth: Pick<BetterMcpAuth<M, F, E, C, P, B>, "decide" | "visible"> & {
    readonly operations?: OperationTable;
  },
  options: BetterMcpServerOptions = {},
): BetterMcpServer<S, M, F, E, C, P> {
  const register = server.registerTool.bind(server);
  const delegationOnly = options.permissions === "server";
  const gates = new Map<string, GatedTool>();

  const registerTool = (
    name: string,
    config: BetterToolConfig<StandardSchemaWithJSON | undefined, undefined>,
    cb: (...params: unknown[]) => ToolReturn,
  ): unknown => {
    const { permission: declared, enforcement, operation, ...rest } = config;

    const resolved = toolPermission(auth.operations, name, declared, operation);

    if (resolved === undefined) {
      throw new TypeError(
        `withBetterSupabaseMcp: tool "${name}" has no permission. Set permission, or permission: null for a tool every caller may run.`,
      );
    }

    const gate: GatedTool = {
      info: {
        name,
        ...(config.annotations ? { annotations: config.annotations } : {}),
      },
      // `null` is the explicit decision that the tool is public.
      ...(resolved === null ? {} : { permission: resolved }),
      ...(enforcement === undefined ? {} : { enforcement }),
      delegationOnly,
    };

    // SAFETY: the SDK calls tool callbacks as (args, ctx) or (ctx); the context is always last.
    const registered = (
      register as (name: string, config: unknown, cb: unknown) => unknown
    )(name, delegationOnly ? config : rest, async (...params: unknown[]) => {
      // SAFETY: the SDK passes its ServerContext as the last argument.
      const ctx = params.at(-1) as McpContext;
      const args = params.length > 1 ? params[0] : undefined;
      const verdict = await auth.decide(gate, args, ctx);

      if (!verdict.allowed) {
        return verdict.result;
      }

      const bsb = verdict.context;
      const extended = withExtra(ctx, { db: bsb.db, auth: bsb.auth, bsb });

      return cb(...params.slice(0, -1), extended);
    });

    gates.set(name, gate);

    return registered;
  };

  Object.defineProperty(server, "registerTool", {
    value: registerTool,
    configurable: true,
    writable: true,
  });

  middlewareHost(server)?.use("tools/list", async (request, ctx, next) =>
    visibleResult(await next(request, ctx), gates, (tools) =>
      auth.visible(tools, ctx),
    ),
  );

  // SAFETY: registerTool is replaced above with the wrapper BetterMcpServer describes.
  // oxlint-disable-next-line anti-slop/no-chained-type-assertions -- S's own registerTool type does not overlap the wrapper's; the property was replaced above.
  return server as unknown as BetterMcpServer<S, M, F, E, C, P>;
}
