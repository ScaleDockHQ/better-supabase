import type { ExplainPermissionToolOptions } from "./explain-permission-call.ts";
import type { McpTool } from "./mcp.ts";

import {
  EXPLAIN_PERMISSION_TOOL,
  explainPermissionCall,
} from "./explain-permission-call.ts";
import { defineTool } from "./mcp.ts";

export type {
  ExplainPermission,
  ExplainPermissionToolOptions,
} from "./explain-permission-call.ts";

/**
 * A read-only MCP tool that answers why a member does or doesn't hold a
 * permission key: the verdict, the roles, the keys that match and a reason.
 * Without `userId` it explains the caller. Pass it in `createMcp({ tools })`.
 * With the permissions block, its SQL decides who may ask about whom, so the
 * tool adds no check; an `explain` function makes that decision itself.
 */
export function explainPermissionTool(
  options: ExplainPermissionToolOptions,
): McpTool<never, never, never> {
  return defineTool({
    ...EXPLAIN_PERMISSION_TOOL,
    name: options.name ?? EXPLAIN_PERMISSION_TOOL.name,
    // The permissions block's SQL decides who may ask about whom.
    permission: null,
    run: (args: unknown, ctx) =>
      explainPermissionCall(
        options,
        args,
        ctx.auth.kind === "user" ? ctx.auth.user.id : undefined,
      ),
  });
}
