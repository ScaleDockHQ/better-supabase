import type { AttachmentsEvents } from "../../blocks/attachments/events.ts";
import type { BlockSqlEvents, BlockSqlNames } from "../context.ts";

import { declareRead } from "../reads.ts";

const EVENTS: BlockSqlEvents<AttachmentsEvents> = {
  "object.uploaded": { subject: "objects", payload: ["bucket", "path"] },
  "attachment.uploaded": {
    subject: "attachments",
    payload: [
      "attachmentId",
      "organizationId",
      "subjectType",
      "subjectId",
      "uploadedBy",
      "mimeType",
      "size",
    ],
  },
  "attachment.scanned": {
    subject: "attachments",
    payload: ["attachmentId", "organizationId", "status", "uploadedBy"],
    retries: true,
  },
  "attachment.replaced": {
    subject: "attachments",
    payload: [
      "attachmentId",
      "organizationId",
      "subjectType",
      "subjectId",
      "uploadedBy",
      "version",
    ],
  },
  "attachment.restored": {
    subject: "attachments",
    payload: [
      "attachmentId",
      "organizationId",
      "subjectType",
      "subjectId",
      "version",
    ],
  },
};

/**
 * The keys a `blocks.attachments.on.<type>` entry takes besides the base
 * subject keys. The `on=attachments` table tag reads the same list (ADR 1358).
 */
export const ON_KEYS = [
  "bucket",
  "allowedMimeTypes",
  "permissions",
  "scope",
  "upload",
] as const;

/** The keys the attachment reads return next to the extra columns. */
export const RESERVED = ["fields"] as const;

export const NAMES: BlockSqlNames = {
  entities: {
    attachment: { table: "attachments", singular: "attachment", primary: true },
  },
  events: EVENTS,
  options: [
    "bucket",
    "requireScan",
    "maxSize",
    "allowedMimeTypes",
    "path",
    "scanBuckets",
    "publicBuckets",
    "offline",
    "topic",
    "sources",
  ],
  reads: [
    declareRead(
      "list",
      "list_attachments",
      {
        tenant: { param: "tenant", type: "id" },
        subjectType: { param: "subject_type", type: "text", optional: true },
        subjectId: { param: "subject_id", type: "text", optional: true },
      },
      ["json"],
      "The files on one record, or the tenant's files, oldest first.",
      ["attachments"],
    ),
    declareRead(
      "counts",
      "attachment_counts",
      {
        tenant: { param: "tenant", type: "id" },
        subjectType: { param: "subject_type", type: "text" },
        subjectIds: { param: "subject_ids", type: "text[]" },
      },
      "json",
      "How many files each record has, keyed by record id.",
      ["attachments"],
    ),
  ],
  tables: {
    attachments: {
      name: "attachments",
      lifecycle: { user: "uploadedBy", tenant: "tenant" },
      columns: {
        id: "id",
        tenant: "tenant_id",
        subjectType: "subject_type",
        subjectId: "subject_id",
        bucket: "bucket",
        path: "object_path",
        name: "name",
        mimeType: "mime_type",
        size: "size",
        status: "status",
        detail: "scan_detail",
        uploadedBy: "uploaded_by",
        createdAt: "created_at",
        uploadedAt: "uploaded_at",
        scannedAt: "scanned_at",
        sha256: "sha256",
        hashVerifiedAt: "hash_verified_at",
        detectedMimeType: "detected_mime_type",
        metadata: "metadata",
        version: "version",
        width: "width",
        height: "height",
        pages: "pages",
        documentType: "document_type_id",
        source: "source",
        externalId: "external_id",
        storage: "storage_status",
        sourcePath: "source_path",
      },
      app: {},
      optional: [
        "metadata",
        "detail",
        "width",
        "height",
        "pages",
        "scannedAt",
        "sha256",
        "hashVerifiedAt",
        "detectedMimeType",
        "documentType",
        "source",
        "externalId",
        "storage",
        "sourcePath",
      ],
      typed: ["status"],
    },
    documentTypes: {
      name: "attachment_document_types",
      lifecycle: { tenant: "tenant" },
      columns: {
        id: "id",
        tenant: "tenant_id",
        key: "key",
        name: "name",
        fields: "fields",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
      app: {},
    },
    versions: {
      name: "attachment_versions",
      lifecycle: { user: "uploadedBy", tenant: "tenant" },
      columns: {
        id: "id",
        tenant: "tenant_id",
        attachment: "attachment_id",
        version: "version",
        bucket: "bucket",
        path: "object_path",
        name: "name",
        mimeType: "mime_type",
        size: "size",
        width: "width",
        height: "height",
        pages: "pages",
        status: "status",
        detail: "scan_detail",
        uploadedBy: "uploaded_by",
        uploadedAt: "uploaded_at",
        scannedAt: "scanned_at",
        sha256: "sha256",
        hashVerifiedAt: "hash_verified_at",
        archivedAt: "archived_at",
      },
      app: {},
      optional: [
        "width",
        "height",
        "pages",
        "detail",
        "scannedAt",
        "sha256",
        "hashVerifiedAt",
        "archivedAt",
      ],
      typed: ["status"],
    },
    scans: {
      name: "scanned_objects",
      columns: {
        bucket: "bucket",
        path: "object_path",
        status: "status",
        detail: "scan_detail",
        createdAt: "created_at",
        scannedAt: "scanned_at",
      },
      app: {},
      optional: ["detail", "createdAt"],
      typed: ["status"],
    },
    cleanup: {
      name: "attachment_cleanup",
      columns: {
        bucket: "bucket",
        path: "path",
        queuedBy: "queued_by",
        queuedAt: "queued_at",
        attempts: "attempts",
      },
      app: {},
    },
  },
};
