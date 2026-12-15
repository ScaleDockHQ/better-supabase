import type { Permissions } from "../blocks/permissions/permissions.ts";

// Kept apart from `mcp.ts` so the MCP SDK registrar does not load the
// built-in MCP server.

/** What a call carries besides the member and the key. */
export interface ExplainPermissionRequest {
  /**
   * The tenant the call names, when the tool takes one (`tenant`). The model
   * chose it, so check the member against it.
   */
  readonly tenant?: string;
  /** The tool call's context: the MCP SDK's, or the one `createMcp` passes. */
  readonly context: unknown;
}

/**
 * Answers why `userId` holds or lacks `key`, from an authorization provider's
 * own data. It may return the explanation, a promise of it, or a `Result`; a
 * failed `Result` or a thrown error becomes a tool error.
 */
export type ExplainPermission = (
  userId: string,
  key: string,
  request: ExplainPermissionRequest,
) => unknown;

/** The tenant argument of the tool. */
export interface ExplainPermissionTenant {
  /** The argument's name, such as `workspaceId`. Default: `tenant`. */
  readonly argument?: string;
  readonly description?: string;
  /** Refuses a call without a tenant. Default: false. */
  readonly required?: boolean;
}

interface ToolOptions {
  /** The tool's name. Default: `explain_permission`. */
  readonly name?: string;
  /** Replaces the tool's description. */
  readonly description?: string;
  /**
   * Lets a call name the tenant to explain in, for members of several tenants.
   * `true` takes it as `tenant`. Without it, the tool has no such argument and
   * the caller's own tenant counts.
   */
  readonly tenant?: boolean | ExplainPermissionTenant;
  /** Explains the caller only: the tool takes no `userId`. Default: false. */
  readonly self?: boolean;
}

/**
 * Where the tool gets its answer: the permissions block's client, or an
 * `explain` function for an authorization provider that answers from its own
 * data. With both, `explain` answers.
 */
export type ExplainPermissionToolOptions = ToolOptions &
  (
    | {
        /** The permissions client the tool asks. */
        readonly permissions: Permissions;
        /** Answers in place of the permissions client. */
        readonly explain?: ExplainPermission;
      }
    | {
        readonly permissions?: undefined;
        /** Answers why a member holds or lacks a key. */
        readonly explain: ExplainPermission;
      }
  );

/** The tool's title, description, input JSON Schema and annotations. */
export const EXPLAIN_PERMISSION_TOOL = {
  name: "explain_permission",
  title: "Explain a permission",
  description:
    "Says why a member holds or lacks one permission key: the verdict, the member's roles, the granted keys that match and a reason. Without userId it explains the caller.",
  inputSchema: {
    type: "object",
    properties: {
      key: {
        type: "string",
        description: "The permission key, such as tasks.write.",
      },
      userId: {
        type: "string",
        description: "The member to explain. Defaults to the caller.",
      },
    },
    required: ["key"],
    additionalProperties: false,
  },
  annotations: { readOnlyHint: true, idempotentHint: true },
} as const;

const ARGUMENT_NAME = /^[A-Za-z][A-Za-z0-9_]*$/;

interface TenantArgument {
  readonly name: string;
  readonly description: string;
  readonly required: boolean;
}

/** The tool's tenant argument, if it takes one. */
function tenantArgument(
  option: ToolOptions["tenant"],
): TenantArgument | undefined {
  if (option === undefined || option === false) {
    return undefined;
  }

  const own = option === true ? {} : option;
  const name = own.argument ?? "tenant";

  if (!ARGUMENT_NAME.test(name) || name === "key" || name === "userId") {
    throw new TypeError(
      `better-supabase: ${JSON.stringify(name)} can't name the tenant argument of explain_permission`,
    );
  }

  return {
    name,
    description:
      own.description ??
      "The tenant to explain in. Defaults to the caller's tenant.",
    required: own.required === true,
  };
}

/** The JSON Schema of an argument of the tool. */
interface ArgumentSchema {
  readonly type: "string";
  readonly description: string;
}

/** The tool's input, as `tools/list` shows it. */
export interface ExplainPermissionInputSchema {
  readonly type: "object";
  readonly properties: Readonly<Record<string, ArgumentSchema>>;
  readonly required: readonly string[];
  readonly additionalProperties: false;
}

/** The tool's input JSON Schema with the arguments `options` turns on and off. */
export function explainPermissionSchema(
  options: Pick<ToolOptions, "tenant" | "self">,
): ExplainPermissionInputSchema {
  const { key, userId } = EXPLAIN_PERMISSION_TOOL.inputSchema.properties;
  const tenant = tenantArgument(options.tenant);

  return {
    type: "object",
    properties: {
      key,
      ...(options.self === true ? {} : { userId }),
      ...(tenant === undefined
        ? {}
        : {
            [tenant.name]: { type: "string", description: tenant.description },
          }),
    },
    required: tenant?.required === true ? ["key", tenant.name] : ["key"],
    additionalProperties: false,
  };
}

/** The tool's description: the app's, or the default for the arguments it takes. */
export function explainPermissionDescription(
  options: Pick<ToolOptions, "description" | "self">,
): string {
  return (
    options.description ??
    (options.self === true
      ? "Says why you hold or lack one permission key: the verdict, your roles, the granted keys that match and a reason."
      : EXPLAIN_PERMISSION_TOOL.description)
  );
}

const textArg = (args: unknown, key: string): string | undefined => {
  const entries: readonly (readonly [string, unknown])[] =
    typeof args === "object" && args !== null ? Object.entries(args) : [];

  const value: unknown = entries.find(([name]) => name === key)?.[1];

  return typeof value === "string" && value !== "" ? value : undefined;
};

/**
 * One call of the tool: reads `key`, `userId` and the tenant from `args`, falls
 * back to `caller` for the user, and asks `explain` or the permissions client.
 */
export function explainPermissionCall(
  options: ExplainPermissionToolOptions,
  args: unknown,
  caller: string | undefined,
  context: unknown,
): unknown {
  const key = textArg(args, "key");

  if (key === undefined) {
    throw new TypeError("explain_permission needs a key");
  }

  const userId =
    (options.self === true ? undefined : textArg(args, "userId")) ?? caller;

  if (userId === undefined) {
    throw new TypeError("explain_permission needs a userId");
  }

  const argument = tenantArgument(options.tenant);

  const tenant =
    argument === undefined ? undefined : textArg(args, argument.name);

  if (argument?.required === true && tenant === undefined) {
    throw new TypeError(`explain_permission needs a ${argument.name}`);
  }

  const { explain, permissions } = options;
  const named = tenant === undefined ? {} : { tenant };

  if (explain) {
    return explain(userId, key, { ...named, context });
  }

  // Without `explain`, the options type requires `permissions`.
  return permissions?.explain({ userId, key, ...named }).orThrow();
}
