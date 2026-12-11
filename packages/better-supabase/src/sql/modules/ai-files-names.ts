import type { BlockSqlContext, BlockSqlNames } from "../context.ts";
import type { BlockSqlUpgrade } from "../module-types.ts";

import { TRAINED_ALGORITHMIC_MEDIA } from "../../blocks/ai-files/provenance.ts";
import { sqlString } from "../../core/template.ts";

export { TRAINED_ALGORITHMIC_MEDIA };

export const FILES = {
  id: "id",
  tenant: "tenant_id",
  owner: "owner_id",
  chat: "chat_id",
  project: "project_id",
  bucket: "bucket",
  path: "path",
  mediaType: "media_type",
  filename: "filename",
  size: "byte_size",
  sha256: "sha256",
  status: "status",
  source: "source",
  aiGenerated: "ai_generated",
  digitalSourceType: "digital_source_type",
  c2paStatus: "c2pa_status",
  createdAt: "created_at",
  uploadedAt: "uploaded_at",
  expiresAt: "expires_at",
} as const;

export const PROVIDER_FILES = {
  file: "file_id",
  provider: "provider",
  reference: "reference",
  expiresAt: "expires_at",
  createdAt: "created_at",
} as const;

export const DOCUMENTS = {
  id: "id",
  tenant: "tenant_id",
  owner: "owner_id",
  chat: "chat_id",
  kind: "kind",
  title: "title",
  version: "current_version",
  createdAt: "created_at",
  updatedAt: "updated_at",
} as const;

/**
 * The versions subject type of a document: its versions are rows of the
 * versions block, with the text and the message that wrote it in content.
 */
const AI_DOCUMENT_SUBJECT = "ai_document";

/**
 * The subject type after `blocks.ai-files.entities`; `ctx` is the ai-files
 * context.
 */
export function aiDocumentSubject(ctx: BlockSqlContext): string {
  return ctx.naming.rename(AI_DOCUMENT_SUBJECT);
}

export const SUGGESTIONS = {
  id: "id",
  document: "document_id",
  version: "version",
  original: "original_text",
  suggested: "suggested_text",
  description: "description",
  createdBy: "created_by",
  createdAt: "created_at",
  resolvedAt: "resolved_at",
  accepted: "accepted",
} as const;

export const NAMES: BlockSqlNames = {
  entities: {
    ai_document: { table: "documents", singular: "ai_document", primary: true },
  },
  options: ["bucket", "maxSize", "allowedMimeTypes", "pendingTtl"],
  tables: {
    files: {
      name: "ai_files",
      columns: FILES,
      lifecycle: { user: "owner", tenant: "tenant" },
      app: {},
      optional: [
        "project",
        "sha256",
        "source",
        "aiGenerated",
        "digitalSourceType",
        "c2paStatus",
        "uploadedAt",
        "expiresAt",
      ],
      typed: ["status", "source"],
    },
    providerFiles: {
      name: "ai_provider_files",
      columns: PROVIDER_FILES,
      app: {},
      optional: ["expiresAt", "createdAt"],
    },
    documents: {
      name: "ai_documents",
      columns: DOCUMENTS,
      lifecycle: { user: "owner", tenant: "tenant" },
      app: {},
      optional: ["createdAt", "updatedAt"],
      typed: ["kind"],
    },
    suggestions: {
      name: "ai_suggestions",
      columns: SUGGESTIONS,
      lifecycle: { user: "createdBy" },
      app: {},
      optional: ["description", "createdBy", "createdAt"],
    },
  },
};

/**
 * Version 3 to 4: the provenance columns, with generated files backfilled as
 * `trainedAlgorithmicMedia`.
 */
export const provenanceUpgrade: BlockSqlUpgrade = {
  from: 3,
  description:
    "ai_files gains ai_generated, digital_source_type (an IPTC digital source type URI) and c2pa_status (absent, invalid, valid or trusted; null until read). store_ai_file marks a generated file as trainedAlgorithmicMedia, the step backfills generated files the same way, and set_ai_file_provenance (service role) records a C2PA reading or a generated file.",
  sql: (ctx) => {
    if (!ctx.has("files", "aiGenerated")) {
      return "";
    }

    const table = ctx.table("files");
    const generated = ctx.col("files", "aiGenerated");

    const sourceType = ctx.has("files", "digitalSourceType")
      ? ctx.col("files", "digitalSourceType")
      : undefined;

    const backfill =
      sourceType === undefined
        ? ""
        : `, ${sourceType} = coalesce(${sourceType}, ${sqlString(TRAINED_ALGORITHMIC_MEDIA)})`;

    return [
      `alter table ${table} add column if not exists ${generated} boolean not null default false;`,
      sourceType === undefined
        ? ""
        : `alter table ${table} add column if not exists ${sourceType} text;`,
      ctx.has("files", "c2paStatus")
        ? `alter table ${table} add column if not exists ${ctx.col("files", "c2paStatus")} text;`
        : "",
      ctx.has("files", "source")
        ? `update ${table} set ${generated} = true${backfill} where ${ctx.col("files", "source")} = 'generated';`
        : "",
    ]
      .filter((statement) => statement !== "")
      .join("\n");
  },
};
