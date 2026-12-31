import type { StandardJSONSchemaV1 } from "@standard-schema/spec";

import { unauthorizedResponse } from "@supabase/server/oauth-protected-resource";

import type {
  AnyAuthorizer,
  AuthzVersionCache,
  PermissionRef,
} from "../core/authorizer.ts";
import type { DecisionEvent } from "../core/decision.ts";
import type { BetterSupabase } from "../core/define.ts";
import type { DbError } from "../core/errors.ts";
import type { AnyFunctions, AnyModels, TableKey } from "../schema/types.ts";
import type { ApprovalCall } from "./approval.ts";
import type { ToolSchemaTarget } from "./dialect.ts";
import type { JsonRpcRequest } from "./json-rpc.ts";
import type {
  BetterMcp,
  McpOptions,
  McpTool,
  ToolContext,
  ToolDefinition,
  ToolRef,
  ToolResourceOptions,
} from "./mcp-types.ts";
import type { ServerDescription, ToolInfo, ToolResult } from "./protocol.ts";

import {
  authorizationActorOf,
  decisionKey,
  emitDecision,
} from "../core/decision.ts";
import { dbError } from "../core/errors.ts";
import { methodNotAllowed, problemResponse } from "../core/problem.ts";
import { validate } from "../core/standard.ts";
import { boundedTtlCache } from "../core/ttl-cache.ts";
import { warnOnce } from "../core/warn-once.ts";
import { adapterBase } from "../server/adapter-base.ts";
import { flushEvents } from "../server/adapter.ts";
import { withExtra } from "../server/extra.ts";
import { defineResource } from "../server/resource.ts";
import { guard, settle, undelegatedClient } from "../server/respond.ts";
import { createServer, extendServer } from "../server/server.ts";
import { tableJsonDefs } from "../spec/table-json-defs.ts";
import { approvalElicitor, pendingApproval, resumeError } from "./approval.ts";
import { schemaTargetFor, toolDialects } from "./dialect.ts";
import {
  discovery,
  endpointPreflight,
  isMetadataRequest,
  metadataPreflight,
  refuseForeign,
  withCors,
} from "./http.ts";
import {
  HEADER_MISMATCH,
  INVALID_PARAMS,
  INVALID_REQUEST,
  META_CAPABILITIES,
  META_VERSION,
  METHOD_NOT_FOUND,
  PARSE_ERROR,
  RESOURCE_NOT_FOUND,
  UNSUPPORTED_PROTOCOL_VERSION,
  headerName,
  isObject,
  isRpcRequest,
  quoted,
  rpcError,
} from "./json-rpc.ts";
import {
  checkTool,
  contextOf,
  missingRole,
  permittedTools,
  toolPermission,
  undelegatedTool,
} from "./permissions.ts";
import {
  discoverResult,
  initializeResult,
  isModernMessage,
  LIST_TTL_MS,
  MCP_PROTOCOL_VERSION,
  modernResult,
  problemResult,
  SUPPORTED_VERSIONS,
  textResult,
} from "./protocol.ts";
import { resourceMetadata } from "./resource-metadata.ts";
import {
  budgetedResult,
  budgetFor,
  DEFAULT_RESULT_BUDGET,
  listWithin,
} from "./result-budget.ts";
import { defaultOperations, tableTools } from "./table-tools.ts";
import { isViewOnly, rendersViews, toolMeta, uiRegistry } from "./ui.ts";

export { MCP_PROTOCOL_VERSION } from "./protocol.ts";

export type { ToolAnnotations, ToolInfo, ToolResult } from "./protocol.ts";

export type { TableOperations } from "./table-tools.ts";

export type {
  BetterMcp,
  McpOptions,
  McpTimingEvent,
  McpTimingHook,
  McpTool,
  ToolContext,
  ToolDecision,
  ToolDefinition,
  ToolRef,
  ToolResourceOptions,
  ToolResources,
} from "./mcp-types.ts";

/** A custom tool. Pass it in `createMcp({ tools: [...] })`. */
export function defineTool<
  M extends AnyModels,
  F extends AnyFunctions,
  E,
  I = Record<string, unknown>,
  C = unknown,
  P = unknown,
  Ref = unknown,
  B = unknown,
>(
  definition: ToolDefinition<M, F, E, I, C, P, Ref, B>,
): McpTool<M, F, E, C, P, B> {
  if (!/^[A-Za-z0-9_.-]{1,64}$/.test(definition.name)) {
    throw new TypeError(
      `Invalid tool name "${definition.name}": use 1-64 letters, digits, "_", "-" or "."`,
    );
  }

  // SAFETY: a Standard Schema input carries ~standard, and every JSON Schema
  // field on it is optional.
  const standard = definition.input?.["~standard"] as
    | Partial<StandardJSONSchemaV1.Props>
    | undefined;

  const convert =
    definition.inputSchema === undefined ? standard?.jsonSchema : undefined;

  const inputSchema =
    definition.inputSchema ??
    convert?.input({
      target: definition.jsonSchemaTarget ?? "draft-2020-12",
    }) ??
    (definition.input ? undefined : { type: "object", properties: {} });

  if (!inputSchema) {
    throw new TypeError(
      `Tool "${definition.name}": the input schema has no JSON Schema; pass inputSchema`,
    );
  }

  const { $schema: _, ...schema } = inputSchema;

  return {
    ...(convert
      ? {
          inputSchemaFor: (target: ToolSchemaTarget) => {
            try {
              const { $schema: _dialect, ...converted } = convert.input({
                target,
              });

              return converted;
            } catch {
              // A library may not convert to every target; the caller then
              // rewrites the default schema instead.
              return;
            }
          },
        }
      : {}),
    info: {
      name: definition.name,
      ...(definition.title ? { title: definition.title } : {}),
      description: definition.description,
      inputSchema: schema,
      ...(definition.outputSchema
        ? { outputSchema: definition.outputSchema }
        : {}),
      ...(definition.annotations
        ? { annotations: definition.annotations }
        : {}),
      ...toolMeta(definition.ui),
    },
    ...(definition.input ? { input: definition.input } : {}),
    ...(definition.meta === undefined ? {} : { meta: definition.meta }),
    permission: definition.permission,
    ...(definition.enforcement === undefined
      ? {}
      : { enforcement: definition.enforcement }),
    ...(definition.operation === undefined
      ? {}
      : { operation: definition.operation }),
    ...(definition.resultBudget === undefined
      ? {}
      : { resultBudget: definition.resultBudget }),
    ...(definition.untrusted === undefined
      ? {}
      : { untrusted: definition.untrusted }),
    run: (args: never, ctx) => definition.run(args, ctx),
  };
}

/** What a model can do about a custom tool result that was cut. */
const CUSTOM_CUT_HINT =
  "Do not treat the cut values as complete. Call the tool again with narrower arguments, such as a filter or a smaller page, if it takes them.";

/** Callers whose visible tool lists are kept; the oldest goes first. */
const VISIBLE_LISTS_MAX = 1000;

/**
 * An MCP server (Streamable HTTP, stateless) whose tools run as the caller: the
 * Bearer token from the MCP client is verified and every query goes through
 * RLS. Answers 401 with RFC 9728 metadata so clients can sign in with Supabase
 * Auth's OAuth server.
 */
export function createMcp<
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
  options: McpOptions<M, F, E, C, P, PermissionRef<A>, B> & {
    readonly authorizer?: A;
    readonly versions?: V;
  },
): BetterMcp<M, F, E, C, P, PermissionRef<A>, B, V> {
  if (options.cookies === true && !options.allowedOrigins?.length) {
    throw new Error(
      "createMcp: `cookies: true` needs `allowedOrigins`. A cookie would let any page the user visits call the tools.",
    );
  }

  if (options.resource !== undefined && options.auth?.audience === undefined) {
    warnOnce(
      "mcp-audience",
      "createMcp: `resource` is set but `auth.audience` is left at `authenticated`, so any Supabase user token is accepted, not only one issued for this server. Set auth.audience to the resource your tokens name.",
    );
  }

  const server = createServer(betterSupabase, options);
  const { expose } = adapterBase(server, options);

  const elicitor =
    options.approval?.elicitation === undefined
      ? undefined
      : approvalElicitor(options.approval.elicitation);

  const defs = tableJsonDefs(betterSupabase.meta, options.json ?? {});

  /** A call `authorize` refused; `scopes` is empty for a plain tool error. */
  interface Refusal {
    readonly refusal: string;
    readonly scopes: readonly string[];
  }

  type Invocation = ToolResult | Refusal;

  interface Entry extends ToolRef {
    readonly permission?: unknown;
    /**
     * The listed tool with its schemas in `target`'s dialect, built once per
     * target.
     */
    infoFor(target: ToolSchemaTarget): ToolInfo;
    call(
      args: unknown,
      ctx: ToolContext<M, F, E, C, P, B>,
    ): Promise<Invocation>;
  }

  const views = uiRegistry(options.uiResources ?? {});
  const registry = new Map<string, Entry>();
  const hasViews = Object.keys(options.uiResources ?? {}).length > 0;
  let allTools: ToolInfo[] | undefined;
  const listed = new Map<ToolSchemaTarget, ToolInfo[]>();
  /** Bumped on every registration, so cached visible lists built before it miss. */
  let generation = 0;

  const register = (entry: Entry): void => {
    if (registry.has(entry.info.name)) {
      throw new TypeError(`Duplicate MCP tool "${entry.info.name}"`);
    }

    views.check(entry.info);
    registry.set(entry.info.name, entry);
    allTools = undefined;
    listed.clear();
    generation += 1;
  };

  const failure = (error: DbError): ToolResult =>
    problemResult(error, { expose });

  /** Sends one decision about a call to `onDecision`. */
  const decide = (
    ctx: ToolContext<M, F, E, C, P, B>,
    tool: string,
    permission: unknown,
    outcome: DecisionEvent["outcome"],
    reason?: string,
  ): void => {
    if (options.onDecision === undefined) {
      return;
    }

    const context = contextOf(ctx.db);
    const key = decisionKey(server.authorizer, permission);

    emitDecision(options.onDecision, {
      principal: context?.actor?.id,
      actor: authorizationActorOf(context?.claims),
      permission: key,
      outcome,
      ...(reason === undefined ? {} : { reason }),
      tool,
      ...(typeof context?.requestId === "string"
        ? { requestId: context.requestId }
        : {}),
    });
  };

  /** The decision a call's error stands for; a later failure was granted. */
  const outcomeOf = (
    error: DbError | undefined,
  ): readonly [DecisionEvent["outcome"], string | undefined] => {
    if (error?.kind !== "forbidden") {
      return ["granted", undefined];
    }

    return [
      error.code === "APPROVAL_REQUIRED" ? "approval-required" : "denied",
      error.message,
    ];
  };

  /** Runs a call inside `traceTool` when it is set. */
  const traced = <T>(name: string, run: () => Promise<T>): Promise<T> =>
    options.traceTool === undefined ? run() : options.traceTool({ name }, run);

  const refused = async (
    tool: ToolRef,
    args: unknown,
    ctx: ToolContext<M, F, E, C, P, B>,
  ): Promise<Refusal | undefined> => {
    if (!options.authorize) {
      return undefined;
    }

    const decision = await options.authorize(ctx, tool, args);

    if (decision.allowed) {
      return undefined;
    }

    return {
      refusal: decision.reason ?? `Not allowed to call ${tool.info.name}`,
      scopes: decision.scopes ?? [],
    };
  };

  const isVisible = async (
    tool: ToolRef,
    ctx: ToolContext<M, F, E, C, P, B>,
  ): Promise<boolean> => !options.visible || options.visible(ctx, tool);

  for (const [table, raw] of Object.entries(options.resources ?? {})) {
    if (!raw) {
      continue;
    }

    // SAFETY: options.resources is keyed by table names of M, and
    // Object.entries widens the keys and values.
    const key = table as TableKey<M>;
    // SAFETY: as above, `raw` is the options entry for `key`.
    const entry = raw as ToolResourceOptions<M, TableKey<M>> | true;
    const { meta, ...route } = entry === true ? {} : entry;

    const operations =
      route.operations ??
      defaultOperations(
        options.tableOperations ?? "read",
        betterSupabase.meta.tables[key]?.kind === "view",
      );

    const resource = defineResource(
      betterSupabase,
      key,
      operations === undefined ? route : { ...route, operations },
      server.authorizer,
    );

    const own = entry === true ? undefined : entry.listBudget;
    const budget = budgetFor(resource, options.listBudget, own);

    const { maxBytes } = {
      ...DEFAULT_RESULT_BUDGET,
      ...options.resultBudget,
      ...(entry === true ? undefined : entry.resultBudget),
    };

    for (const { info, operation } of tableTools(resource, defs, budget)) {
      const ref: ToolRef = { info, meta: meta?.[operation] };
      const permission: unknown = resource.plan.permissions[operation];

      register({
        ...ref,
        ...(permission === undefined ? {} : { permission }),
        infoFor: toolDialects(info),
        async call(args, ctx) {
          // SAFETY: resource tools declare an object input schema, and the
          // arguments default to an empty object.
          const input = (args ?? {}) as Record<string, unknown>;
          const refusal = await refused(ref, input, ctx);

          if (refusal) {
            decide(ctx, info.name, permission, "denied", refusal.refusal);

            return refusal;
          }

          const id = resource.keyParam ? input[resource.keyParam] : undefined;
          let error: DbError | undefined;

          const failed = (cause: DbError): ToolResult => {
            error = cause;

            return failure(cause);
          };

          if (operation === "list") {
            const page = await listWithin(
              resource,
              ctx.db,
              input,
              budget,
              failed,
            );

            decide(ctx, info.name, permission, ...outcomeOf(error));

            return page;
          }

          const result = await resource.execute(ctx.db, operation, {
            id,
            query: input,
            data: operation === "update" ? input["patch"] : input,
          });

          decide(
            ctx,
            info.name,
            permission,
            ...outcomeOf(result.ok ? undefined : result.error),
          );

          if (!result.ok) {
            return failure(result.error);
          }

          return operation === "delete"
            ? textResult({ deleted: true })
            : budgetedResult(result.data, { maxBytes });
        },
      });
    }
  }

  const addTool = (declared: McpTool<M, F, E, C, P, B>): void => {
    const resolved = toolPermission(
      options.operations,
      declared.info.name,
      declared.permission,
      declared.operation,
    );

    if (resolved === undefined) {
      throw new TypeError(
        `createMcp: tool "${declared.info.name}" has no permission. Set permission, or permission: null for a tool every caller may run.`,
      );
    }

    // `null` is the explicit decision that the tool is public.
    const permission = resolved ?? undefined;
    const tool = { ...declared, permission };
    const ref: ToolRef = { info: tool.info, meta: tool.meta };
    register({
      ...ref,
      ...(permission === undefined ? {} : { permission }),
      infoFor: toolDialects(tool.info, tool.inputSchemaFor),
      async call(args, ctx) {
        let value: unknown = args ?? {};

        if (tool.input) {
          const parsed = await validate(tool.input, value, "arguments");

          if (!parsed.ok) {
            return failure(parsed.error);
          }

          value = parsed.data;
        }

        const checked = await checkTool(server.authorizer, tool, value, ctx.db);

        if (!checked.ok) {
          decide(ctx, tool.info.name, permission, ...outcomeOf(checked.error));

          return failure(checked.error);
        }

        const refusal = await refused(ref, value, ctx);

        if (refusal) {
          decide(ctx, tool.info.name, permission, "denied", refusal.refusal);

          return refusal;
        }

        decide(ctx, tool.info.name, permission, "granted");

        // SAFETY: value passed the tool's input schema above, so it has the
        // tool's input type.
        const outcome = await settle(() => tool.run(value as never, ctx));

        return outcome.ok
          ? budgetedResult(outcome.data, {
              ...DEFAULT_RESULT_BUDGET,
              ...options.resultBudget,
              ...tool.resultBudget,
              ...(tool.untrusted === undefined
                ? {}
                : { untrusted: tool.untrusted }),
              hint: CUSTOM_CUT_HINT,
            })
          : failure(outcome.error);
      },
    });
  };

  for (const tool of options.tools ?? []) {
    addTool(tool);
  }

  const listTools = (): ToolInfo[] =>
    (allTools ??= [...registry.values()].map((entry) => entry.info));

  const listFor = (target: ToolSchemaTarget): ToolInfo[] => {
    let tools = listed.get(target);

    if (!tools) {
      tools = [...registry.values()].map((entry) => entry.infoFor(target));
      listed.set(target, tools);
    }

    return tools;
  };

  /**
   * A user's visible list per token, for as long as clients may cache it
   * (`ttlMs`). `tools/call` still checks `visible` on every call.
   */
  const visibleLists = boundedTtlCache<
    string,
    { readonly entries: Entry[]; readonly generation: number }
  >({ max: VISIBLE_LISTS_MAX });

  let warned = false;

  /**
   * A tool with a permission and no authorizer to check it is never listed,
   * which is easy to miss.
   */
  const warnHidden = (all: readonly Entry[]): void => {
    if (warned || options.authorizer) {
      return;
    }

    const hidden = all
      .filter((entry) => entry.permission !== undefined)
      .map((entry) => entry.info.name);

    if (hidden.length > 0) {
      warned = true;
      console.warn(
        `createMcp: ${hidden.join(", ")} ${hidden.length === 1 ? "has" : "have"} a permission but no authorizer is set, so tools/list hides ${hidden.length === 1 ? "it" : "them"}. Pass authorizer to createMcp, or drop the permission.`,
      );
    }
  };

  /**
   * Without a `visible` hook or permissions every caller but an agent, which
   * sees only the tools delegated to it, gets the same list, built once.
   */
  const visibleTools = async (
    context: () => ToolContext<M, F, E, C, P, B>,
    target: ToolSchemaTarget,
  ): Promise<ToolInfo[]> => {
    const all = [...registry.values()];
    const gated = all.some((entry) => entry.permission !== undefined);
    const ctx = context();
    const request = contextOf(ctx.db);
    const agent = authorizationActorOf(request?.claims)?.kind === "agent";

    if (!options.visible && !gated && !agent) {
      return listFor(target);
    }

    warnHidden(all);
    const token = ctx.auth.kind === "user" ? ctx.auth.token : undefined;
    const cached = token === undefined ? undefined : visibleLists.get(token);

    if (cached?.generation === generation) {
      return cached.entries.map((entry) => entry.infoFor(target));
    }

    const started = generation;

    const [shown, permitted] = await Promise.all([
      Promise.all(all.map((entry) => isVisible(entry, ctx))),
      permittedTools(
        server.authorizer,
        all.map((entry) => ({ name: entry.info.name, ...entry })),
        request,
      ),
    ]);

    const entries = all.filter(
      (entry, index) =>
        shown[index] &&
        permitted[index] &&
        undelegatedTool(request, entry.info.name) === undefined,
    );

    if (token !== undefined) {
      visibleLists.set(
        token,
        { entries, generation: started },
        Date.now() + LIST_TTL_MS,
      );
    }

    return entries.map((entry) => entry.infoFor(target));
  };

  const urls = discovery(options, () => server.env.url);
  const { metadataUrl } = urls;

  const invoke = async (
    name: string,
    args: unknown,
    ctx: ToolContext<M, F, E, C, P, B>,
    checkVisible = true,
  ): Promise<Invocation> => {
    const entry = registry.get(name);

    try {
      if (!entry || (checkVisible && !(await isVisible(entry, ctx)))) {
        return failure(dbError("not_found", `Unknown tool "${name}"`));
      }

      const undelegated = undelegatedTool(contextOf(ctx.db), name);

      if (undelegated) {
        decide(ctx, name, entry.permission, "denied", undelegated.message);

        return failure(undelegated);
      }

      return await traced(entry.info.name, () => entry.call(args, ctx));
    } catch (cause) {
      return failure(
        dbError(
          "unexpected",
          expose && cause instanceof Error ? cause.message : "The tool failed",
        ),
      );
    }
  };

  const isRefusal = (value: Invocation): value is Refusal => "refusal" in value;

  /**
   * The approval id a client resumes with in `params._meta.approval`. Kept for
   * one release: `approval.elicitation` resumes with the protocol's
   * `requestState`.
   */
  const approvalOf = (meta: unknown): string | undefined =>
    isObject(meta) && typeof meta["approval"] === "string"
      ? meta["approval"]
      : undefined;

  const call: BetterMcp<M, F, E, C, P, PermissionRef<A>, B>["call"] = async (
    name,
    args,
    ctx,
  ) => {
    const outcome = await invoke(name, args, ctx);

    return isRefusal(outcome)
      ? failure(dbError("forbidden", outcome.refusal))
      : outcome;
  };

  const scopes = (options.advertisedScopes ?? []).filter(
    (scope) => scope !== "offline_access",
  );

  const description: ServerDescription = {
    info: {
      name: options.name,
      version: options.version,
      ...(options.title ? { title: options.title } : {}),
    },
    ...(options.instructions ? { instructions: options.instructions } : {}),
  };

  // Workaround for supabase/server#213 and #215: the scope and
  // `insufficient_scope` challenges are built here until `@supabase/server`'s
  // `unauthorizedResponse` takes RFC 6750 scopes and errors.
  const unauthorized = (request: Request): Response => {
    const response = unauthorizedResponse(request, {
      resourceMetadataUrl: metadataUrl(request),
    });

    if (scopes.length > 0) {
      response.headers.set(
        "www-authenticate",
        `${response.headers.get("www-authenticate") ?? "Bearer"}, scope=${quoted(scopes.join(" "))}`,
      );
    }

    return response;
  };

  const forbidden = (
    request: Request,
    message: string,
    needed: readonly string[] = [],
    id: JsonRpcRequest["id"] = null,
  ): Response => {
    const all = [...new Set([...scopes, ...needed])];

    const challenge = [
      'Bearer error="insufficient_scope"',
      `error_description=${quoted(message)}`,
      ...(all.length > 0 ? [`scope=${quoted(all.join(" "))}`] : []),
      `resource_metadata=${quoted(metadataUrl(request))}`,
    ].join(", ");

    const response = rpcError(id, INVALID_REQUEST, message, 403);
    response.headers.set("www-authenticate", challenge);

    return response;
  };

  /**
   * A missing second factor is no scope problem, and an outage is not the
   * caller's fault.
   */
  const refuse = (request: Request, denied: DbError): Response => {
    if (denied.kind === "unauthorized") {
      return unauthorized(request);
    }

    if (denied.kind !== "forbidden") {
      return problemResponse(denied, { expose });
    }

    return denied.code === "INSUFFICIENT_AAL"
      ? rpcError(null, INVALID_REQUEST, denied.message, 403)
      : forbidden(request, denied.message, denied.scopes);
  };

  const unsupportedVersion = (
    id: JsonRpcRequest["id"],
    requested: unknown,
  ): Response =>
    rpcError(
      id,
      UNSUPPORTED_PROTOCOL_VERSION,
      "Unsupported protocol version",
      400,
      { supported: [...SUPPORTED_VERSIONS], requested },
    );

  /**
   * 2026-07-28 requests carry their version and capabilities, mirrored in
   * headers.
   */
  const checkModern = (
    message: JsonRpcRequest,
    header: string | null,
    headers: Headers,
  ): Response | undefined => {
    const meta = message.params?.["_meta"];
    const version = isObject(meta) ? meta[META_VERSION] : undefined;

    if (
      !isObject(meta) ||
      typeof version !== "string" ||
      !isObject(meta[META_CAPABILITIES])
    ) {
      return rpcError(
        message.id,
        INVALID_PARAMS,
        `Requests need _meta["${META_VERSION}"] and _meta["${META_CAPABILITIES}"]`,
        400,
      );
    }

    if (version !== MCP_PROTOCOL_VERSION) {
      return unsupportedVersion(message.id, version);
    }

    const mismatch = (detail: string): Response =>
      rpcError(message.id, HEADER_MISMATCH, `Header mismatch: ${detail}`, 400);

    if (header !== version) {
      return mismatch(`MCP-Protocol-Version must be ${version}`);
    }

    if (headers.get("mcp-method") !== message.method) {
      return mismatch(`Mcp-Method must be ${message.method}`);
    }

    const name =
      message.method === "resources/read"
        ? message.params?.["uri"]
        : message.params?.["name"];

    if (
      (message.method === "tools/call" ||
        message.method === "resources/read") &&
      typeof name === "string"
    ) {
      const sent = headers.get("mcp-name");

      if (sent === null || headerName(sent) !== name) {
        return mismatch(`Mcp-Name must be ${name}`);
      }
    }

    return undefined;
  };

  const { cors = true, allowedOrigins = [] } = options;

  const endpoint = async (request: Request): Promise<Response> => {
    const response = await answer(request);
    flushEvents(server, options.waitUntil);

    return cors ? withCors(response, request, allowedOrigins) : response;
  };

  const answer = async (request: Request): Promise<Response> => {
    const foreign = refuseForeign(request, urls, {
      allowedOrigins,
      allowedHosts: options.allowedHosts,
    });

    if (foreign) {
      return foreign;
    }

    if (request.method === "OPTIONS" && cors) {
      return endpointPreflight(request, allowedOrigins);
    }

    if (request.method !== "POST") {
      return methodNotAllowed(cors ? ["POST", "OPTIONS"] : ["POST"]);
    }

    const header = request.headers.get("mcp-protocol-version");

    if (header && !SUPPORTED_VERSIONS.includes(header)) {
      return unsupportedVersion(null, header);
    }

    const ctx = await server.context(request, {
      cookies: options.cookies ?? false,
    });

    const denied = guard(
      ctx.auth,
      options.allow,
      options.aal,
      options.requiredScopes,
    );

    if (denied) {
      return refuse(request, denied);
    }

    const roleDenied = missingRole(ctx.auth, options.requiredRoles);

    if (roleDenied) {
      return refuse(request, roleDenied);
    }

    const undelegated =
      options.requiredScopes === undefined
        ? undelegatedClient(ctx.auth, scopes)
        : undefined;

    if (undelegated) {
      return refuse(request, undelegated);
    }

    let message: unknown;

    try {
      message = await request.json();
    } catch {
      return rpcError(null, PARSE_ERROR, "Parse error", 400);
    }

    if (!isRpcRequest(message)) {
      return rpcError(
        null,
        INVALID_REQUEST,
        "Expected one JSON-RPC 2.0 message",
        400,
      );
    }

    const modern = isModernMessage(message) || header === MCP_PROTOCOL_VERSION;

    if (modern) {
      const invalid = checkModern(message, header, request.headers);

      if (invalid) {
        return invalid;
      }
    }

    if (message.id === undefined) {
      return new Response(null, { status: 202 });
    }

    const toolContext = (): ToolContext<M, F, E, C, P, B> =>
      withExtra(ctx, { request, signal: request.signal });

    const startedAt = performance.now();
    let responseBytes: number | undefined;

    const reply = (result: object): Response => {
      const payload = {
        jsonrpc: "2.0",
        id: message.id,
        result: modern ? modernResult(result, description) : result,
      };

      const body = JSON.stringify(payload);

      responseBytes = new TextEncoder().encode(body).byteLength;

      return new Response(body, {
        status: 200,
        headers: { "content-type": "application/json" },
      });
    };

    const notFound = (): Response =>
      rpcError(
        message.id,
        METHOD_NOT_FOUND,
        `Method not found: ${message.method}`,
        modern ? 404 : 200,
      );

    const cache = modern ? { ttlMs: LIST_TTL_MS, cacheScope: "private" } : {};

    const dispatch = async (): Promise<Response> => {
      switch (message.method) {
        case "server/discover": {
          return reply(discoverResult(description, views.capabilities));
        }

        case "initialize": {
          return modern
            ? notFound()
            : reply(
                initializeResult(
                  message.params?.["protocolVersion"],
                  description,
                  views.capabilities,
                ),
              );
        }

        case "ping": {
          return modern ? notFound() : reply({});
        }

        case "tools/list": {
          // A request without the header is on 2025-03-26, the revision before
          // the header existed.
          const tools = await visibleTools(
            toolContext,
            schemaTargetFor(
              modern ? MCP_PROTOCOL_VERSION : (header ?? "2025-03-26"),
            ),
          );

          return reply({
            // A tool for views only is no use to a client that says it has none.
            // Older revisions don't repeat the client's capabilities.
            tools:
              modern && !rendersViews(message.params)
                ? tools.filter((tool) => !isViewOnly(tool))
                : tools,
            ...cache,
          });
        }

        case "resources/list": {
          return hasViews
            ? reply({ resources: views.list(), ...cache })
            : notFound();
        }

        case "resources/read": {
          if (!hasViews) {
            return notFound();
          }

          const uri = message.params?.["uri"];
          const contents = views.read(uri);

          return contents === undefined
            ? rpcError(
                message.id,
                modern ? INVALID_PARAMS : RESOURCE_NOT_FOUND,
                "Resource not found",
                200,
                { uri },
              )
            : reply({ contents, ...cache });
        }

        case "tools/call": {
          const name = message.params?.["name"];

          const entry =
            typeof name === "string" ? registry.get(name) : undefined;

          const meta = message.params?.["_meta"];
          const args = message.params?.["arguments"];

          const held: ApprovalCall | undefined =
            elicitor && modern && entry
              ? {
                  tool: entry.info.name,
                  args,
                  resource: urls.resource(request),
                  context: contextOf(ctx.db),
                }
              : undefined;

          const resumed =
            elicitor && held
              ? await elicitor.resume(
                  held,
                  message.params?.["requestState"],
                  message.params?.["inputResponses"],
                )
              : undefined;

          if (resumed?.kind === "refused" || resumed?.kind === "declined") {
            const error = resumeError(resumed.kind, entry?.info.name ?? "");

            decide(
              toolContext(),
              entry?.info.name ?? "",
              entry?.permission,
              "denied",
              error.message,
            );

            return resumed.kind === "declined"
              ? reply(failure(error))
              : rpcError(message.id, INVALID_PARAMS, error.message, 200, {
                  reason: "invalid_request_state",
                });
          }

          const resume =
            resumed?.kind === "resume" ? resumed.approval : approvalOf(meta);

          const context =
            resume === undefined
              ? toolContext()
              : withExtra(
                  await server.context(request, {
                    cookies: options.cookies ?? false,
                    approval: resume,
                  }),
                  { request, signal: request.signal },
                );

          if (!entry || !(await isVisible(entry, context))) {
            return rpcError(
              message.id,
              INVALID_PARAMS,
              `Unknown tool ${JSON.stringify(name)}`,
            );
          }

          const outcome = await invoke(entry.info.name, args, context, false);

          if (!isRefusal(outcome)) {
            const pending = held && pendingApproval(held.tool, outcome);

            const asked =
              elicitor && held && pending
                ? await elicitor.request(
                    held,
                    pending,
                    isObject(meta) ? meta[META_CAPABILITIES] : undefined,
                  )
                : undefined;

            return reply(asked ?? outcome);
          }

          if (outcome.scopes.length > 0) {
            return forbidden(
              request,
              outcome.refusal,
              outcome.scopes,
              message.id,
            );
          }

          return reply(failure(dbError("forbidden", outcome.refusal)));
        }

        default: {
          return notFound();
        }
      }
    };

    const response = await dispatch();

    if (options.onTiming !== undefined) {
      const toolParam =
        message.method === "tools/call" &&
        typeof message.params?.["name"] === "string"
          ? message.params["name"]
          : undefined;

      try {
        options.onTiming({
          method: message.method,
          ...(toolParam === undefined ? {} : { tool: toolParam }),
          durationMs: Math.max(
            0,
            Math.round((performance.now() - startedAt) * 100) / 100,
          ),
          ok: response.status >= 200 && response.status < 400,
          ...(responseBytes === undefined ? {} : { responseBytes }),
        });
      } catch {
        // Timing hooks only observe and never change a response.
      }
    }

    return response;
  };

  const metadata = (request: Request): Response =>
    resourceMetadata(request, {
      resource: urls.resource(request),
      authorizationServers: urls.authorizationServers(request),
      scopes,
      ...(options.resourceDocumentation === undefined
        ? {}
        : { resourceDocumentation: options.resourceDocumentation }),
    });

  type Mcp = BetterMcp<M, F, E, C, P, PermissionRef<A>, B, V>;

  const mcp: Mcp = extendServer<Mcp>(server, {
    get tools() {
      return [...listTools()];
    },
    tool(definition) {
      addTool(defineTool(definition));

      return mcp;
    },
    call,
    endpoint,
    metadata,
    fetch(request) {
      if (isMetadataRequest(request)) {
        return Promise.resolve(
          request.method === "OPTIONS"
            ? metadataPreflight()
            : metadata(request),
        );
      }

      return endpoint(request);
    },
  });

  return mcp;
}
