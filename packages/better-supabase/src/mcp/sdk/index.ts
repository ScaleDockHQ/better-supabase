export {
  createMcpAuth,
  MCP_AUTH_STATE_KEY,
  withBetterSupabaseMcp,
} from "./sdk.ts";

export {
  explainPermissionHandler,
  explainPermissionInput,
  explainPermissionInputSchema,
  registerExplainPermission,
  type ExplainPermissionInput,
  type ExplainPermissionRegistration,
} from "./explain-permission.ts";

export {
  supabaseMcpHandler,
  type SupabaseMcpHandlerOptions,
  type SupabaseMcpLoaders,
} from "./supabase.ts";

export { DEFAULT_SUPABASE_MCP_FEATURES } from "../../core/supabase-mcp.ts";

export type {
  SupabaseMcpFeature,
  SupabaseMcpModule,
  SupabaseMcpPlatformModule,
  SupabaseMcpScope,
} from "../../core/supabase-mcp.ts";

export type {
  BetterMcpAuth,
  BetterMcpServer,
  BetterMcpServerOptions,
  BetterToolCallback,
  BetterToolConfig,
  BetterToolContext,
  BetterToolExtra,
  GatedTool,
  McpAuthOptions,
  McpFetchHandler,
  ToolRegistrar,
  ToolVerdict,
} from "./sdk.ts";

export type {
  ApprovalElicitation,
  ApprovalRequest,
  McpApprovalOptions,
  PendingApproval,
} from "../approval.ts";

export type { AllowedCaller, GuardOptions } from "../../server/respond.ts";
