import type { ImportsEvents } from "../../blocks/imports/events.ts";
import type { BlockSqlEvents, BlockSqlNames } from "../context.ts";

import { CHUNK_TABLE } from "./imports-chunks.ts";
import { MAPPING_TABLE } from "./imports-mappings.ts";
import { PULL_TABLE } from "./imports-pulls.ts";
import { CHANGE_TABLE, REVERT_TABLE } from "./imports-revert.ts";

const EVENTS: BlockSqlEvents<ImportsEvents> = {
  "import.completed": {
    subject: "imports",
    payload: ["organizationId", "id", "count"],
  },
  "import.failed": {
    subject: "imports",
    payload: ["organizationId", "id", "error"],
  },
  "import.entity_completed": {
    subject: "imports",
    payload: ["organizationId", "id", "entity", "counts"],
  },
  "import.reverted": {
    subject: "imports",
    payload: ["organizationId", "id", "counts"],
  },
  "import_mapping.created": {
    subject: "import-mappings",
    payload: ["organizationId", "source", "version"],
  },
  "import_mapping.updated": {
    subject: "import-mappings",
    payload: ["organizationId", "source", "version"],
  },
  "import_mapping.deleted": {
    subject: "import-mappings",
    payload: ["organizationId", "source", "version"],
  },
  // Audit-only: name is the source and id the connection key.
  "import_pull.failed": {
    subject: "import-pulls",
    payload: ["organizationId", "name", "id", "error"],
  },
  "import_pull.recovered": {
    subject: "import-pulls",
    payload: ["organizationId", "name", "id", "error"],
  },
  "import_pull.deleted": {
    subject: "import-pulls",
    payload: ["organizationId", "name", "id", "error"],
  },
};

/** Tables, events and the source-column migration of the imports module. */
export const IMPORT_NAMES: BlockSqlNames = {
  events: EVENTS,
  options: [
    "targets",
    "targetConvention",
    "events",
    "audit",
    "chunks",
    "clientHash",
    "pulls",
    "mappingProfiles",
    "revert",
  ],
  tables: {
    runs: {
      name: "import_runs",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        source: "source",
        status: "status",
        mapping: "mapping",
        counts: "counts",
        errors: "errors",
        diff: "diff",
        dryRun: "dry_run",
        full: "full",
        inputChecksum: "input_checksum",
        correlationId: "correlation_id",
        mapperVersion: "mapper_version",
        scopeAliases: "scope_aliases",
        plan: "plan",
        outcome: "outcome",
        leaseUntil: "lease_expires_at",
        heartbeatAt: "heartbeat_at",
        stagingClosedAt: "staging_closed_at",
        createdBy: "created_by",
        createdAt: "created_at",
        startedAt: "started_at",
        finishedAt: "finished_at",
      },
      typed: ["status"],
    },
    records: {
      name: "import_records",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        source: "source",
        scope: "scope",
        entity: "entity",
        externalKey: "external_key",
        role: "role",
        subjectType: "subject_type",
        subjectId: "subject_id",
        contentHash: "content_hash",
        firstRun: "first_run_id",
        lastRun: "last_run_id",
        subjectUpdatedAt: "subject_imported_updated_at",
        sourceUpdatedAt: "source_updated_at",
        ownedHash: "owned_hash",
        missingSince: "went_missing_at",
      },
    },
    chunks: CHUNK_TABLE,
    pulls: PULL_TABLE,
    mappings: MAPPING_TABLE,
    reverts: REVERT_TABLE,
    changes: CHANGE_TABLE,
    refs: {
      name: "import_refs",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        kind: "kind",
        key: "key",
        payload: "payload",
        createdAt: "created_at",
      },
    },
    issues: {
      name: "import_run_issues",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        run: "run_id",
        tenant: "tenant_id",
        source: "source",
        entity: "entity",
        key: "key",
        kind: "kind",
        code: "code",
        message: "message",
        createdAt: "created_at",
        resolvedAt: "resolved_at",
      },
      optional: ["resolvedAt"],
    },
    dryRunKeys: {
      name: "import_dry_run_keys",
      app: {},
      columns: {
        run: "run_id",
        tenant: "tenant_id",
        entity: "entity",
        scope: "scope",
        externalKey: "external_key",
        action: "action",
        subjectType: "subject_type",
        subjectId: "subject_id",
        createdAt: "created_at",
      },
      lifecycle: { tenant: "tenant" },
    },
    sources: {
      name: "import_sources",
      app: {},
      columns: {
        id: "id",
        labelKey: "label_key",
        descriptionKey: "description_key",
        fileTypes: "file_types",
        entities: "entities",
        docsLink: "docs_link",
      },
      optional: ["docsLink"],
    },
  },
};
