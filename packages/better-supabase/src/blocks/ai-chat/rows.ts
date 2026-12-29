import type { AiMessage, AiMessagePart, AiMessageRole } from "./message.ts";
import type {
  AiApprovalDecisions,
  AiChatInput,
  AiChatLink,
  AiChatParticipant,
  AiChatPatch,
  AiChatRecord,
  AiChatSubject,
  AiChatSummary,
  AiChatShare,
  AiChatShareSummary,
  AiDisplacedRun,
  AiFeedback,
  AiModel,
  AiModerationEvent,
  AiNoticeReceipt,
  AiPendingInput,
  AiProject,
  AiProjectInput,
  AiSaveResult,
  AiStoredMessage,
  AiStreamClaim,
  AiToolApproval,
  AiToolPolicy,
  AiTurnContinuation,
  SharedAiChat,
} from "./records.ts";

import {
  isRecord,
  oneOf,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  stringsOf,
  textOf,
  instantOf,
} from "../shared.ts";
import { AI_MESSAGE_PART_TYPES } from "./message.ts";

export const record = (value: unknown): Readonly<Record<string, unknown>> =>
  isRecord(value) ? value : {};

const optionalNumber = (value: unknown): number | undefined =>
  typeof value === "number" ? value : undefined;

function subjectOf(type: unknown, id: unknown): AiChatSubject | undefined {
  const subjectType = optionalText(type);
  const subjectId = optionalText(id);

  return subjectType === undefined || subjectId === undefined
    ? undefined
    : { type: subjectType, id: subjectId };
}

function summaryOf(text: unknown, through: unknown): AiChatSummary | undefined {
  const summary = optionalText(text);
  const throughMessageId = optionalText(through);

  return summary === undefined || throughMessageId === undefined
    ? undefined
    : { text: summary, throughMessageId };
}

export function chatOf(value: unknown): AiChatRecord {
  const row = recordOf(value, "ai_chat");

  return {
    id: textOf(row["id"]),
    organizationId: optionalText(row["tenant_id"]),
    ownerId: textOf(row["owner_id"]),
    projectId: optionalText(row["project_id"]),
    agentId: optionalText(row["agent_id"]),
    subject: subjectOf(row["subject_type"], row["subject_id"]),
    title: textOf(row["title"] ?? ""),
    model: optionalText(row["model"]),
    visibility: oneOf(
      row["visibility"],
      ["private", "organization", "shared"],
      "private",
    ),
    mode: optionalText(row["mode"]),
    pinned: row["pinned"] === true,
    archivedAt: optionalInstant(row["archived_at"]),
    temporary: row["is_temporary"] === true,
    expiresAt: optionalInstant(row["expires_at"]),
    leafId: optionalText(row["current_leaf_id"]),
    activeStreamId: optionalText(row["active_stream_id"]),
    activeRunId: optionalText(row["active_run_id"]),
    lastMessageAt: instantOf(row["last_message_at"]),
    summary: summaryOf(row["summary"], row["summary_through_id"]),
    createdAt: instantOf(row["created_at"]),
    updatedAt: instantOf(row["updated_at"]),
  };
}

export function projectOf(value: unknown): AiProject {
  const row = recordOf(value, "ai_project");

  return {
    id: textOf(row["id"]),
    organizationId: optionalText(row["tenant_id"]),
    ownerId: textOf(row["owner_id"]),
    name: textOf(row["name"]),
    instructions: textOf(row["instructions"] ?? ""),
    defaultModel: optionalText(row["default_model"]),
    pinned: row["pinned"] === true,
    archivedAt: optionalInstant(row["archived_at"]),
    createdAt: instantOf(row["created_at"]),
    updatedAt: instantOf(row["updated_at"]),
  };
}

const PART_TYPES: ReadonlySet<unknown> = new Set(AI_MESSAGE_PART_TYPES);

/**
 * The table's check constraint admits only canonical parts; this keeps the type
 * honest.
 */
function isPart(value: unknown): value is AiMessagePart {
  return isRecord(value) && PART_TYPES.has(value["type"]);
}

export const ROLES: readonly AiMessageRole[] = [
  "system",
  "user",
  "assistant",
  "tool",
];

/**
 * The `native` column as the path functions return it: JSON text, so the key
 * order of the stored value survives the `jsonb` the row travels in.
 */
function nativeOf(value: unknown): unknown {
  if (typeof value !== "string") {
    return value ?? undefined;
  }

  try {
    const parsed: unknown = JSON.parse(value);

    return parsed ?? undefined;
  } catch {
    return undefined;
  }
}

export function storedOf(value: unknown): AiStoredMessage {
  const row = recordOf(value, "ai_message_path");
  const metadata = row["metadata"];
  const format = textOf(row["format"] ?? "canonical");

  const raw: readonly unknown[] = Array.isArray(row["parts"])
    ? row["parts"]
    : [];

  const parts: readonly AiMessagePart[] = raw.filter(isPart);
  const hasMetadata = isRecord(metadata) && Object.keys(metadata).length > 0;
  const id = textOf(row["id"]);
  const role = oneOf(row["role"], ROLES, "user");

  return {
    id,
    role,
    parts,
    ...(hasMetadata ? { metadata } : {}),
    parentId: optionalText(row["parent_id"]),
    authorId: optionalText(row["author_id"]),
    format,
    native:
      format === "native"
        ? { id, role, parts: raw, ...(hasMetadata ? { metadata } : {}) }
        : nativeOf(row["native"]),
    model: optionalText(row["model"]),
    status: oneOf(row["status"], ["complete", "aborted", "error"], "complete"),
    createdAt: instantOf(row["created_at"]),
    siblingCount: optionalNumber(row["sibling_count"]) ?? 1,
    siblingIndex: optionalNumber(row["sibling_index"]) ?? 0,
  };
}

export function savedOf(value: unknown): AiSaveResult {
  const row = recordOf(value, "ai_message");

  return {
    messageId: textOf(row["message_id"]),
    parentId: optionalText(row["parent_id"]),
    created: row["created"] === true,
  };
}

/** Reads an approval row from the module's JSON. */
export function approvalOf(value: unknown): AiToolApproval {
  const row = recordOf(value, "ai_tool_approval");

  return {
    approvalId: textOf(row["approval_id"]),
    chatId: textOf(row["chat_id"]),
    runId: optionalText(row["run_id"]),
    messageId: optionalText(row["message_id"]),
    tool: textOf(row["tool"]),
    toolCallId: textOf(row["tool_call_id"]),
    input: row["input"] ?? undefined,
    decision: oneOf(
      row["decision"],
      ["pending", "approved", "denied"],
      "pending",
    ),
    reason: optionalText(row["reason"]),
    signature: optionalText(row["signature"]),
    decidedBy: optionalText(row["decided_by"]),
    decidedAt: optionalInstant(row["decided_at"]),
    requestId: optionalText(row["request_id"]),
    consumedAt: optionalInstant(row["consumed_at"]),
    createdAt: instantOf(row["created_at"]),
  };
}

function displacedOf(value: unknown): AiDisplacedRun | undefined {
  const row = record(value);
  const runId = optionalText(row["run_id"]);

  return runId === undefined
    ? undefined
    : {
        runId,
        streamId: optionalText(row["stream_id"]),
        engine: optionalText(row["engine"]) ?? "ai-sdk",
        externalRunId: optionalText(row["external_run_id"]),
      };
}

/** Reads what `claim_ai_chat_stream` answers. */
export function claimOf(value: unknown): AiStreamClaim {
  const row = recordOf(value, "claim_ai_chat_stream");
  const displaced = displacedOf(row["displaced"]);

  return {
    claimed: row["claimed"] === true,
    streamId: optionalText(row["stream_id"]),
    runId: optionalText(row["run_id"]),
    ...(displaced && { displaced }),
    ...(row["stop_requested"] === true ? { stopRequested: true } : {}),
  };
}

const CONTINUE_REASONS = [
  "pending",
  "not_durable",
  "continued",
  "busy",
] as const;

/**
 * Reads what the turn functions answer. A claim without its ids is read as "not
 * durable", so a caller never resumes a turn the database did not claim.
 */
export function continuationOf(value: unknown): AiTurnContinuation {
  const row = record(value);
  const chatId = optionalText(row["chat_id"]);
  const streamId = optionalText(row["stream_id"]);
  const runId = optionalText(row["run_id"]);
  const externalRunId = optionalText(row["external_run_id"]);

  if (
    row["continued"] === true &&
    chatId &&
    streamId &&
    runId &&
    externalRunId
  ) {
    return {
      continued: true,
      resumed: row["resumed"] === true,
      chatId,
      streamId,
      runId,
      externalRunId,
      messageId: optionalText(row["message_id"]),
      displaced: displacedOf(row["displaced"]),
    };
  }

  return {
    continued: false,
    reason: oneOf(row["reason"], CONTINUE_REASONS, "not_durable"),
    pending: optionalNumber(row["pending"]) ?? 0,
  };
}

/** Reads what `decide_ai_tool_approvals` answers. */
export function approvalDecisionsOf(value: unknown): AiApprovalDecisions {
  const approvals = record(value)["approvals"];

  return {
    turn: continuationOf(value),
    approvals: Array.isArray(approvals) ? approvals.map(approvalOf) : [],
  };
}

const POLICIES: readonly AiToolPolicy[] = ["auto", "ask", "deny"];

export function policyOf(value: unknown): AiToolPolicy | undefined {
  return POLICIES.find((policy) => policy === value);
}

export function inputOf(value: unknown): AiPendingInput {
  const row = recordOf(value, "ai_pending_input");
  const answer = row["answer"];

  return {
    id: textOf(row["id"]),
    chatId: textOf(row["chat_id"]),
    runId: optionalText(row["run_id"]),
    toolCallId: optionalText(row["tool_call_id"]),
    question: textOf(row["question"] ?? ""),
    schema: row["schema"] ?? undefined,
    answer: isRecord(answer) && "value" in answer ? answer["value"] : answer,
    answeredAt: optionalInstant(row["answered_at"]),
    createdAt: instantOf(row["created_at"]),
  };
}

export function feedbackOf(value: unknown): AiFeedback {
  const row = recordOf(value, "rate_ai_message");
  const rating = row["rating"];

  return {
    chatId: textOf(row["chat_id"]),
    messageId: textOf(row["message_id"]),
    rating: rating === 1 || rating === -1 ? rating : 0,
    reason: optionalText(row["reason"]),
    comment: optionalText(row["comment"]),
  };
}

export function noticeOf(value: unknown): AiNoticeReceipt {
  const row = recordOf(value, "record_ai_notice");

  return {
    chatId: textOf(row["chat_id"]),
    userId: textOf(row["user_id"]),
    version: textOf(row["version"]),
    locale: optionalText(row["locale"]),
    shownAt: instantOf(row["shown_at"]),
  };
}

export function shareOf(value: unknown): AiChatShare {
  const row = recordOf(value, "list_ai_chat_shares");

  return {
    id: textOf(row["id"]),
    leafId: textOf(row["leaf_id"]),
    createdBy: optionalText(row["created_by"]),
    createdAt: instantOf(row["created_at"]),
    revokedAt: optionalInstant(row["revoked_at"]),
  };
}

export function sharedOf(value: unknown): SharedAiChat {
  const row = recordOf(value, "get_shared_ai_chat");
  const chat = record(row["chat"]);

  return {
    chat: {
      id: textOf(chat["id"]),
      title: textOf(chat["title"] ?? ""),
      model: optionalText(chat["model"]),
      createdAt: instantOf(chat["created_at"]),
    },
    leafId: textOf(row["leaf_id"]),
    messages: recordsOf(row["messages"], "get_shared_ai_chat").map(storedOf),
  };
}

export function modelOf(value: unknown): AiModel {
  const row = recordOf(value, "allowed_ai_models");

  return {
    id: textOf(row["model_id"]),
    provider: textOf(row["provider"]),
    name: textOf(row["name"]),
    pricing: record(row["pricing"]),
    capabilities: record(row["capabilities"]),
    plans: stringsOf(row["plans"]),
    enabled: row["enabled"] !== false,
    refreshedAt: optionalInstant(row["refreshed_at"]),
  };
}

export function moderationOf(value: unknown): AiModerationEvent {
  const row = recordOf(value, "ai_moderation_event");

  return {
    id: textOf(row["id"]),
    organizationId: optionalText(row["tenant_id"]),
    chatId: optionalText(row["chat_id"]),
    messageId: optionalText(row["message_id"]),
    userId: optionalText(row["user_id"]),
    stage: oneOf(row["stage"], ["input", "output", "tool"], "input"),
    category: textOf(row["category"] ?? ""),
    score: optionalNumber(row["score"]),
    action: oneOf(row["action"], ["allow", "flag", "redact", "block"], "flag"),
    createdAt: instantOf(row["created_at"]),
  };
}

/** The fields `create_ai_chat` reads, from the ones the input names. */
export function chatFields(input: AiChatInput): Record<string, unknown> {
  const fields: Record<string, unknown> = {};

  if (input.id !== undefined) {
    fields["id"] = input.id;
  }

  if (input.title !== undefined) {
    fields["title"] = input.title;
  }

  if (input.model !== undefined) {
    fields["model"] = input.model;
  }

  if (input.projectId !== undefined) {
    fields["project_id"] = input.projectId;
  }

  if (input.agentId !== undefined) {
    fields["agent_id"] = input.agentId;
  }

  if (input.subject !== undefined) {
    fields["subject_type"] = input.subject.type;
    fields["subject_id"] = input.subject.id;
  }

  if (input.visibility !== undefined) {
    fields["visibility"] = input.visibility;
  }

  if (input.mode !== undefined) {
    fields["mode"] = input.mode;
  }

  if (input.pinned !== undefined) {
    fields["pinned"] = input.pinned;
  }

  if (input.temporary !== undefined) {
    fields["is_temporary"] = input.temporary;
  }

  if (input.ownerId !== undefined) {
    fields["owner_id"] = input.ownerId;
  }

  return fields;
}

export function patchFields(patch: AiChatPatch): Record<string, unknown> {
  const fields: Record<string, unknown> = {};

  if (patch.title !== undefined) {
    fields["title"] = patch.title;
  }

  if (patch.model !== undefined) {
    fields["model"] = patch.model;
  }

  if (patch.projectId !== undefined) {
    fields["project_id"] = patch.projectId;
  }

  if (patch.visibility !== undefined) {
    fields["visibility"] = patch.visibility;
  }

  if (patch.mode !== undefined) {
    fields["mode"] = patch.mode;
  }

  if (patch.pinned !== undefined) {
    fields["pinned"] = patch.pinned;
  }

  if (patch.archived !== undefined) {
    fields["archived"] = patch.archived;
  }

  return fields;
}

export function projectFields(input: AiProjectInput): Record<string, unknown> {
  const fields: Record<string, unknown> = {};

  if (input.name !== undefined) {
    fields["name"] = input.name;
  }

  if (input.instructions !== undefined) {
    fields["instructions"] = input.instructions;
  }

  if (input.defaultModel !== undefined) {
    fields["default_model"] = input.defaultModel;
  }

  if (input.pinned !== undefined) {
    fields["pinned"] = input.pinned;
  }

  if (input.archived !== undefined) {
    fields["archived"] = input.archived;
  }

  return fields;
}

export const canonical = (message: AiMessage): Record<string, unknown> => ({
  id: message.id,
  role: message.role,
  parts: message.parts,
  ...(message.metadata === undefined ? {} : { metadata: message.metadata }),
});

/** The SDK's own message as the module stores it with `parts: "native"`. */
export function nativeMessage(value: unknown): Record<string, unknown> {
  const row = recordOf(value, "native message");
  const metadata = row["metadata"];

  return {
    id: row["id"],
    role: row["role"],
    parts: row["parts"],
    ...(metadata === undefined ? {} : { metadata }),
  };
}

export function participantOf(value: unknown): AiChatParticipant {
  const row = recordOf(value, "ai_chat_participant");

  return {
    id: optionalText(row["id"]),
    chatId: textOf(row["chat_id"]),
    kind: oneOf(
      row["kind"],
      ["user", "team", "customer", "external", "contact"],
      "user",
    ),
    userId: optionalText(row["user_id"]),
    teamId: optionalText(row["team_id"]),
    customerUserId: optionalText(row["customer_id"]),
    email: optionalText(row["email"]),
    contactId: optionalText(row["contact_id"]),
    role: oneOf(row["role"], ["owner", "viewer", "editor"], "viewer"),
    addedBy: optionalText(row["added_by"]),
    createdAt: optionalInstant(row["created_at"]),
    fields: record(row["fields"]),
  };
}

/**
 * The chat block over the `ai-chat` SQL module: chats with a message tree,
 * projects, stream claims, tool approvals, feedback, share links, the model
 * catalog and moderation events. It names no AI SDK; the adapters in
 * `better-supabase/ai-sdk` convert to and from it.
 */

export function shareSummaryOf(value: unknown): AiChatShareSummary {
  const row = recordOf(value, "ai_chat_share_summary");

  return {
    chatId: textOf(row["chat_id"]),
    users: recordsOf(row["users"] ?? [], "ai_chat_share_summary.users").map(
      (user) => ({
        userId: textOf(user["user_id"]),
        role: oneOf(user["role"], ["owner", "viewer", "editor"], "viewer"),
      }),
    ),
    teamCount: Number(row["team_count"] ?? 0),
    hasLink: row["has_link"] === true,
  };
}

export function linkOf(value: unknown): AiChatLink {
  const row = recordOf(value, "ai_chat_link");

  return { chatId: textOf(row["chat_id"]), token: textOf(row["token"]) };
}
