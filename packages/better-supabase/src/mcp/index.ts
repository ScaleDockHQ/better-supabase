export { createMcp, defineTool, MCP_PROTOCOL_VERSION } from "./mcp.ts";

export {
  type ExplainPermission,
  type ExplainPermissionRequest,
  type ExplainPermissionTenant,
  explainPermissionTool,
  type ExplainPermissionToolOptions,
} from "./explain-permission.ts";

export { answerLine, answerMessage, problemResult } from "./protocol.ts";

export type {
  ApprovalElicitation,
  McpApprovalOptions,
  PendingApproval,
} from "./approval.ts";

export {
  resourceMetadata,
  type ResourceMetadataInput,
} from "./resource-metadata.ts";

export {
  budgetedResult,
  DEFAULT_LIST_BUDGET,
  DEFAULT_RESULT_BUDGET,
  fitValue,
  rowResult,
  untrustedText,
} from "./result-budget.ts";

export type {
  BudgetedResultOptions,
  ListBudget,
  ResultBudget,
  Truncation,
  ValueCut,
} from "./result-budget.ts";

export type { ProtocolServer, ServerDescription } from "./protocol.ts";

export type {
  BetterMcp,
  McpOptions,
  McpTimingEvent,
  McpTimingHook,
  McpTool,
  TableOperations,
  ToolAnnotations,
  ToolContext,
  ToolDecision,
  ToolDefinition,
  ToolInfo,
  ToolRef,
  ToolResourceOptions,
  ToolResources,
  ToolResult,
} from "./mcp.ts";

export { UI_EXTENSION, UI_MIME_TYPE } from "./ui.ts";

export type {
  ToolAudience,
  ToolUi,
  UiCsp,
  UiPermission,
  UiResources,
  UiView,
} from "./ui.ts";

export type { GuardOptions } from "../server/respond.ts";

export type {
  AuthorizationActor,
  DecisionEvent,
  DecisionSink,
  ToolTracer,
  TracedTool,
} from "../core/decision.ts";

export type { ResourceRouteOptions } from "../server/resource-types.ts";

export { operationTool } from "./operation.ts";

export type { OperationToolOptions } from "./operation.ts";
