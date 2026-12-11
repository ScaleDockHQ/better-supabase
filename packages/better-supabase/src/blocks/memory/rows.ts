import type {
  MemoryDocument,
  MemoryHit,
  MemoryOrigin,
  MemoryRecord,
  MemoryScope,
  MemoryView,
  RecalledMessage,
} from "./types.ts";

import {
  isRecord,
  oneOf,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
  instantOf,
  optionalInstant,
} from "../shared.ts";

const SCOPES: readonly MemoryScope[] = [
  "user",
  "agent",
  "chat",
  "project",
  "organization",
  "record",
];

const scopeOf = (value: unknown): MemoryScope =>
  oneOf(textOf(value), SCOPES, "user");

const ORIGINS: readonly MemoryOrigin[] = ["user", "agent", "import", "system"];

// An unknown origin reads as agent, the untrusted one.
const originOf = (value: unknown): MemoryOrigin =>
  value === undefined || value === null
    ? "user"
    : oneOf(textOf(value), ORIGINS, "agent");

export function memoryOf(value: unknown): MemoryRecord {
  const row = recordOf(value, "memories");
  const subjectType = optionalText(row["subject_type"]);
  const subjectId = optionalText(row["subject_id"]);
  const confidence = row["confidence"];

  return {
    id: textOf(row["id"]),
    organizationId: optionalText(row["tenant_id"]) ?? null,
    ownerId: optionalText(row["owner_id"]),
    scope: scopeOf(row["scope"]),
    agentId: optionalText(row["agent_id"]),
    chatId: optionalText(row["chat_id"]),
    projectId: optionalText(row["project_id"]),
    subject:
      subjectType === undefined || subjectId === undefined
        ? undefined
        : { type: subjectType, id: subjectId },
    kind: row["kind"] === "core" ? "core" : "archival",
    path: optionalText(row["path"]),
    content: textOf(row["content"]),
    version: Number(row["version"] ?? 1),
    embeddingModel: optionalText(row["embedding_model"]),
    sourceMessageId: optionalText(row["source_message_id"]),
    category: optionalText(row["category"]),
    confidence: typeof confidence === "number" ? confidence : undefined,
    expiresAt: optionalInstant(row["expires_at"]),
    useCount: Number(row["use_count"] ?? 0),
    lastUsedAt: optionalInstant(row["last_used_at"]),
    origin: originOf(row["origin"]),
    createdBy: optionalText(row["created_by"]),
    createdAt: instantOf(row["created_at"]),
    updatedAt: instantOf(row["updated_at"]),
  };
}

export function hitOf(value: unknown): MemoryHit {
  const row = recordOf(value, "memory_search");
  const similarity = row["similarity"];

  return {
    ...memoryOf(row),
    score: Number(row["score"]),
    rank: Number(row["rank"] ?? 0),
    similarity: typeof similarity === "number" ? similarity : undefined,
  };
}

export function viewOf(value: unknown): MemoryView | undefined {
  if (!isRecord(value)) {
    return undefined;
  }

  if (value["type"] === "file") {
    return {
      type: "file",
      path: textOf(value["path"]),
      content: textOf(value["content"]),
      version: Number(value["version"]),
    };
  }

  return {
    type: "directory",
    path: textOf(value["path"]),
    entries: recordsOf(value["entries"], "memory_view").map((entry) => ({
      path: textOf(entry["path"]),
      size: Number(entry["size"]),
    })),
  };
}

export function documentOf(value: unknown): MemoryDocument {
  const row = recordOf(value, "memory_document");

  return { content: textOf(row["content"]), version: textOf(row["version"]) };
}

export function recalledOf(value: unknown): readonly RecalledMessage[] {
  return recordsOf(value, "recall_ai_messages").map((row) => ({
    chatId: textOf(row["chat_id"]),
    messageId: textOf(row["message_id"]),
    rank: Number(row["rank"] ?? 0),
    similarity:
      typeof row["similarity"] === "number" ? row["similarity"] : undefined,
  }));
}
