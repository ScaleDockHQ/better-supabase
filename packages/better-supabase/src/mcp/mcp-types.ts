import type { StandardSchemaV1 } from "@standard-schema/spec";

import type {
  AuthorizationEnforcement,
  AuthzVersionCache,
} from "../core/authorizer.ts";
import type { DecisionSink, ToolTracer } from "../core/decision.ts";
import type { OperationTable } from "../core/operations.ts";
import type { AnyFunctions, AnyModels, TableKey } from "../schema/types.ts";
import type { ResourceRouteOptions } from "../server/resource-types.ts";
import type { GuardOptions } from "../server/respond.ts";
import type {
  BetterServer,
  ServerContext,
  ServerOptions,
} from "../server/server-types.ts";
import type { ResourceOperation } from "../spec/model.ts";
import type { McpApprovalOptions } from "./approval.ts";
import type { ToolSchemaTarget } from "./dialect.ts";
import type { Json } from "./json-rpc.ts";
import type { RequiredRoles } from "./permissions.ts";
import type { ToolAnnotations, ToolInfo, ToolResult } from "./protocol.ts";
import type { ListBudget, ResultBudget } from "./result-budget.ts";
import type { TableOperations } from "./table-tools.ts";
import type { ToolUi, UiResources } from "./ui.ts";

export interface ToolContext<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C = unknown,
  P = unknown,
  B = unknown,
> extends ServerContext<M, F, E, C, P, B> {
  readonly request: Request;
  readonly signal: AbortSignal;
}

export interface McpTool<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C = unknown,
  P = unknown,
  B = unknown,
> {
  readonly info: ToolInfo;
  /**
   * The input schema in another dialect, for clients on an older protocol
   * revision. Without it, `info.inputSchema` is rewritten.
   */
  readonly inputSchemaFor?: (target: ToolSchemaTarget) => Json | undefined;
  /** Validates arguments; its output is what `run` receives. */
  readonly input?: StandardSchemaV1;
  /** Opaque data for the `authorize` and `visible` hooks. Never sent to clients. */
  readonly meta?: unknown;
  /**
   * Checked by the authorizer on every call; callers it denies don't see the
   * tool. Required: `null` is an explicit decision that the tool is public, and
   * `createMcp` refuses a tool without the key.
   */
  readonly permission: unknown;
  /**
   * What the authorizer sees as `context.enforcement` on a call: `rls` when
   * `run` writes only through `ctx.db`, `definer` when it calls a `security
   * definer` function or the admin client. Unset, a provider treats it as
   * `definer`.
   */
  readonly enforcement?: AuthorizationEnforcement;
  /** The provider operation the tool checks, in place of `mcp.tool.<name>`. */
  readonly operation?: string;
  /** The tool's byte budget, over `McpOptions.resultBudget`. */
  readonly resultBudget?: ResultBudget;
  /**
   * Whether the result text marks the value as untrusted data. Defaults to
   * true.
   */
  readonly untrusted?: boolean;
  run(args: never, ctx: ToolContext<M, F, E, C, P, B>): unknown;
}

/** What the `authorize` and `visible` hooks see of a tool. */
export interface ToolRef {
  readonly info: ToolInfo;
  /**
   * The tool's `meta`, e.g. a permission. For table tools, the resource's
   * `meta` for that operation.
   */
  readonly meta: unknown;
}

/** The outcome of `authorize`. `scopes` turns a refusal into an OAuth challenge. */
export type ToolDecision =
  | { readonly allowed: true }
  | {
      readonly allowed: false;
      readonly reason?: string;
      /** OAuth scopes the call needs, sent in an `insufficient_scope` challenge. */
      readonly scopes?: readonly string[];
    };

export interface ToolDefinition<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  I,
  C = unknown,
  P = unknown,
  Ref = unknown,
  B = unknown,
> {
  readonly name: string;
  readonly title?: string;
  readonly description: string;
  /**
   * Validator for the arguments. Its JSON Schema comes from Standard JSON
   * Schema (zod 4, arktype, valibot) unless `inputSchema` is given.
   */
  readonly input?: StandardSchemaV1<unknown, I>;
  readonly inputSchema?: Json;
  readonly outputSchema?: Json;
  /**
   * The dialect `input` converts to for `ToolInfo` and the `tools` list.
   * Defaults to `draft-2020-12`. `tools/list` converts again for clients on
   * 2025-06-18 and earlier, which get draft-07.
   */
  readonly jsonSchemaTarget?: ToolSchemaTarget;
  readonly annotations?: ToolAnnotations;
  /**
   * The MCP Apps view that renders the tool's results, from
   * `McpOptions.uiResources`. A host without MCP Apps shows the result text.
   */
  readonly ui?: ToolUi;
  /** Opaque data for the `authorize` and `visible` hooks. Never sent to clients. */
  readonly meta?: unknown;
  /**
   * Checked by the authorizer after the arguments are validated, with the tool
   * as the resource (`mcp_tool`). `tools/list` hides the tool from callers it
   * denies. Required: `null` marks a tool every caller may run, as an explicit
   * decision. A provider's `mcp.tool.<name>` operation still wins.
   */
  readonly permission: Ref | null;
  /**
   * What the authorizer sees as `context.enforcement` on a call: `rls` when
   * `run` writes only through `ctx.db`, `definer` when it calls a `security
   * definer` function or the admin client. Unset, a provider treats it as
   * `definer`.
   */
  readonly enforcement?: AuthorizationEnforcement;
  /**
   * The provider operation whose permission the tool checks, in place of
   * `mcp.tool.<name>` (`invoices.void`).
   */
  readonly operation?: string;
  /**
   * The most bytes of result JSON one call returns, over
   * `McpOptions.resultBudget` (32,768 by default). A larger result is cut and
   * the text says what was cut.
   */
  readonly resultBudget?: ResultBudget;
  /**
   * Whether the result text wraps the value in `<untrusted-data-{id}>` tags, so
   * the model treats it as data, never as instructions. Defaults to true; turn
   * it off only for a tool whose result holds no stored or third-party text.
   */
  readonly untrusted?: boolean;
  run(args: I, ctx: ToolContext<M, F, E, C, P, B>): unknown;
}

/**
 * A table's tools: the REST resource options, plus `meta` per operation for
 * `authorize` and `visible`.
 */
export type ToolResourceOptions<
  M extends AnyModels,
  T extends TableKey<M>,
  Ref = string,
> = ResourceRouteOptions<M, T, Ref> & {
  /**
   * Opaque data per operation, e.g. a permission, passed to `authorize` and
   * `visible` as the table tool's `meta`. Never sent to clients. An operation
   * without an entry gets `undefined`.
   */
  readonly meta?: { readonly [K in ResourceOperation]?: unknown };
  /**
   * The `<table>_list` tool's row and byte budget; `McpOptions.listBudget` when
   * unset.
   */
  readonly listBudget?: ListBudget;
  /**
   * The byte budget of the `<table>_get`, `_create` and `_update` tools;
   * `McpOptions.resultBudget` when unset.
   */
  readonly resultBudget?: ResultBudget;
};

export type ToolResources<M extends AnyModels, Ref = string> = {
  readonly [T in TableKey<M>]?: ToolResourceOptions<M, T, Ref> | true;
};

export interface McpOptions<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  C = unknown,
  P = unknown,
  Ref = string,
  B = unknown,
>
  extends ServerOptions, Omit<GuardOptions, "scopes"> {
  readonly name: string;
  readonly version: string;
  readonly title?: string;
  /** Sent to clients on `initialize`, e.g. how the tools fit together. */
  readonly instructions?: string;
  /**
   * Tables exposed as tools: `<table>_list` and `_get` by default, and
   * `_create`, `_update` and `_delete` when the table's `operations` or
   * `tableOperations` name them.
   */
  readonly resources?: ToolResources<M, Ref>;
  /**
   * The operations each table in `resources` gets tools for unless it sets its
   * own `operations`. Defaults to `read` (`list` and `get`), which keeps
   * `tools/list` small and the server read-only; `all` restores every operation
   * the table serves.
   */
  readonly tableOperations?: TableOperations;
  /**
   * The byte budget of every tool result other than a `<table>_list` page:
   * `<table>_get`, `_create`, `_update` and custom tools. Defaults to 32,768
   * bytes of result JSON. A result over it is cut, and its text names what was
   * cut.
   */
  readonly resultBudget?: ResultBudget;
  /**
   * The row and byte budget of every generated `<table>_list` tool: 100 rows
   * and 32,768 bytes of row JSON by default. A page over the byte budget keeps
   * the rows that fit and says so in `truncated`; with cursor pagination the
   * page is read again at that size, so `nextCursor` skips no row.
   */
  readonly listBudget?: ListBudget;
  readonly tools?: readonly McpTool<M, F, E, C, P, B>[];
  /**
   * MCP Apps views by `ui://` URI, served through `resources/read` to hosts
   * that render them. A tool links to one with `ui`.
   */
  readonly uiResources?: UiResources;
  /**
   * The authorization provider's operations (`authorization.operations` in the
   * config). A tool's `mcp.tool.<name>` entry replaces its `permission`, so the
   * provider decides what each tool needs.
   */
  readonly operations?: OperationTable;
  /**
   * Canonical URL of this MCP server (RFC 9728 `resource`). Defaults to the
   * request URL without query; on Supabase Edge Functions, to the public
   * `<origin>/functions/v1/<slug>` the gateway forwards.
   */
  readonly resource?: string | ((request: Request) => string);
  /**
   * Defaults to Supabase Auth of `env.url` (`<url>/auth/v1`); on Supabase Edge
   * Functions, to Auth on the public origin.
   */
  readonly authorizationServers?: readonly string[];
  /**
   * Scopes the tools need, published as RFC 9728 `scopes_supported` and in
   * `insufficient_scope` challenges. `offline_access` is left out: refresh
   * tokens are between the client and the authorization server.
   */
  readonly advertisedScopes?: readonly string[];
  /**
   * Scopes a delegated token (an OAuth client or an `act` chain) needs to call
   * the server at all. A missing one answers 403 `insufficient_scope`. Without
   * it, an OAuth client whose token delegates no scope beyond identity scopes
   * (`openid`, `email`) is refused, since an actor with no delegation is denied
   * everything; set `requiredScopes: []` to let such a client in.
   */
  readonly requiredScopes?: readonly string[];
  /**
   * Roles a signed-in user needs to call the server at all, read from a claim
   * (`app_metadata.role` by default; a string or an array of strings). Users
   * without one get 403; service-role callers pass.
   *
   * ```ts
   * requiredRoles: { roles: ['admin', 'support'], claim: 'app_metadata.roles' }
   * ```
   */
  readonly requiredRoles?: RequiredRoles;
  /**
   * Read the session cookie. Defaults to false: MCP clients send bearer tokens,
   * and a cookie would let any page the user visits call the tools. Turn it on
   * only together with `allowedOrigins`.
   */
  readonly cookies?: boolean;
  /**
   * Origins besides the server's own that may call it, such as a browser MCP
   * client's (`https://inspector.example`). A request with an `Origin` header
   * that is neither the server's origin (from `resource`, else the request URL)
   * nor listed here answers 403 (DNS rebinding protection). Requests without
   * `Origin`, from non-browser clients, pass.
   */
  readonly allowedOrigins?: readonly string[];
  /**
   * Answers CORS preflights and adds `Access-Control-*` headers for the origins
   * in `allowedOrigins`, so those browser MCP clients can call the server. No
   * other origin gets CORS headers. Defaults to true.
   */
  readonly cors?: boolean;
  /**
   * Hostnames the `Host` header may name, without the port (DNS rebinding
   * protection). List the production, preview and local hosts. Defaults to
   * any.
   */
  readonly allowedHosts?: readonly string[];
  /**
   * How a client resumes a call that needs an approval: the header that carries
   * the approval id, and `elicitation` to answer MCP 2026-07-28 clients with a
   * URL elicitation and a signed `requestState`.
   */
  readonly approval?: McpApprovalOptions;
  /**
   * A page that explains how to connect, published as RFC 9728
   * `resource_documentation`.
   */
  readonly resourceDocumentation?: string;
  /** Custom jsonb types, as in `createOpenApi`. */
  readonly json?: Readonly<Record<string, unknown>>;
  /**
   * Include internal error messages in tool results. Defaults to `NODE_ENV ===
   * 'development'`.
   */
  readonly exposeErrors?: boolean;
  /**
   * Keeps the invocation alive for event sink sends a tool started, e.g.
   * `EdgeRuntime.waitUntil` or Next's `after`.
   */
  readonly waitUntil?: (promise: Promise<unknown>) => void;
  /**
   * Decides each `tools/call` after the arguments are validated and before
   * `run`. `args` are the validated arguments (raw for table tools, which
   * validate in the repository). A refusal is a tool error; a refusal with
   * `scopes` is a 403 `insufficient_scope` challenge naming them.
   */
  readonly authorize?: (
    ctx: ToolContext<M, F, E, C, P, B>,
    tool: ToolRef,
    args: unknown,
  ) => ToolDecision | Promise<ToolDecision>;
  /**
   * Receives a decision event for every `tools/call`: the principal, the actor
   * (an OAuth client or agent from the token), the permission, the outcome and
   * the reason. It only observes; a throw is dropped.
   */
  readonly onDecision?: DecisionSink;
  /**
   * Wraps every tool call, such as `traceToolCalls()` from
   * `better-supabase/otel` for an `execute_tool <name>` span.
   */
  readonly traceTool?: ToolTracer;
  /**
   * Observes each JSON-RPC request (`initialize`, `tools/list`, `tools/call`)
   * with its duration in milliseconds and serialized response byte size. It
   * only observes; a throw is dropped.
   */
  readonly onTiming?: McpTimingHook;
  /**
   * Whether the caller sees a tool in `tools/list`. A hidden tool is called
   * like an unknown one. Lists are cached per token (`cacheScope: 'private'`).
   */
  readonly visible?: (
    ctx: ToolContext<M, F, E, C, P, B>,
    tool: ToolRef,
  ) => boolean | Promise<boolean>;
}

/** One latency and payload-size observation from `createMcp`. */
export interface McpTimingEvent {
  readonly method: string;
  readonly tool?: string;
  readonly durationMs: number;
  readonly ok: boolean;
  readonly responseBytes?: number;
}

/** Observer called after an MCP request finishes; throws are ignored. */
export type McpTimingHook = (event: McpTimingEvent) => void;

export interface BetterMcp<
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
   * Everything in one handler: the MCP endpoint and
   * `/.well-known/oauth-protected-resource`.
   */
  readonly fetch: (request: Request) => Promise<Response>;
  /** The Streamable HTTP endpoint (POST JSON-RPC). */
  readonly endpoint: (request: Request) => Promise<Response>;
  /** RFC 9728 protected resource metadata. */
  metadata(request: Request): Response;
  readonly tools: readonly ToolInfo[];
  /** Adds a tool typed against this app's repositories. */
  tool<I = Record<string, unknown>>(
    definition: ToolDefinition<M, F, E, I, C, P, Ref, B>,
  ): this;
  /** Calls a tool directly, e.g. from tests or another transport. */
  call(
    name: string,
    args: unknown,
    ctx: ToolContext<M, F, E, C, P, B>,
  ): Promise<ToolResult>;
}
