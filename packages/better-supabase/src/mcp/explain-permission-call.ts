import type { Permissions } from "../blocks/permissions/permissions.ts";

// Kept apart from `mcp.ts` so the MCP SDK registrar does not load the
// built-in MCP server.

/**
 * Answers why `userId` holds or lacks `key`, from an authorization provider's
 * own data. It may return the explanation, a promise of it, or a `Result`; a
 * failed `Result` or a thrown error becomes a tool error.
 */
export type ExplainPermission = (userId: string, key: string) => unknown;

interface NamedTool {
  /** The tool's name. Default: `explain_permission`. */
  readonly name?: string;
}

/**
 * Where the tool gets its answer: the permissions block's client, or an
 * `explain` function for an authorization provider that answers from its own
 * data. With both, `explain` answers.
 */
export type ExplainPermissionToolOptions = NamedTool &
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

const textArg = (args: unknown, key: string): string | undefined => {
  const entries: readonly (readonly [string, unknown])[] =
    typeof args === "object" && args !== null ? Object.entries(args) : [];

  const value: unknown = entries.find(([name]) => name === key)?.[1];

  return typeof value === "string" && value !== "" ? value : undefined;
};

/**
 * One call of the tool: reads `key` and `userId` from `args`, falls back to
 * `caller` for the user, and asks `explain` or the permissions client.
 */
export function explainPermissionCall(
  options: ExplainPermissionToolOptions,
  args: unknown,
  caller: string | undefined,
): unknown {
  const key = textArg(args, "key");

  if (key === undefined) {
    throw new TypeError("explain_permission needs a key");
  }

  const userId = textArg(args, "userId") ?? caller;

  if (userId === undefined) {
    throw new TypeError("explain_permission needs a userId");
  }

  const { explain, permissions } = options;

  if (explain) {
    return explain(userId, key);
  }

  // Without `explain`, the options type requires `permissions`.
  return permissions?.explain({ userId, key }).orThrow();
}
