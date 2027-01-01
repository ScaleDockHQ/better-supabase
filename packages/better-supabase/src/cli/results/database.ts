import * as v from "valibot";

import { databasePolicy } from "./policy.ts";
import {
  count,
  either,
  fileChanges,
  flag,
  number,
  object,
  oneOf,
  open,
  optional,
  planned,
  text,
  texts,
  timings,
  upgradeNeeded,
} from "./shared.ts";

export const dbQuery: v.GenericSchema = either(
  object({ ran: texts, singleTransaction: flag }),
  object({ ran: texts, failed: text }),
);

const issue = object({
  code: text,
  severity: text,
  source: text,
  path: text,
  table: text,
  message: text,
  file: optional(text),
});

const diagnostic = object({
  code: text,
  severity: oneOf("error", "warning", "info"),
  subject: optional(open),
  message: text,
  context: optional(open),
});

const statement = object({ file: text, stmt: text });

const proof = v.variant("status", [
  v.strictObject({ status: v.literal("proved") }),
  v.strictObject({ status: v.literal("failed"), problems: texts }),
  v.strictObject({ status: v.literal("skipped"), reason: text }),
]);

export const dbDiff: v.GenericSchema = either(
  object({ engine: v.literal("supabase"), command: texts }),
  object({
    engine: v.literal("in-stack"),
    fellBack: flag,
    cache: oneOf("hit", "miss", "off"),
    changes: flag,
    policy: databasePolicy,
    issues: v.array(issue),
    accessWidening: v.array(
      object({ kind: text, object: text, message: text }),
    ),
    warnings: v.array(
      object({
        code: text,
        severity: oneOf("warning", "error"),
        message: text,
        file: optional(text),
        line: optional(count),
        routineState: optional(oneOf("invalid", "unvalidated")),
      }),
    ),
    diagnostics: v.array(diagnostic),
    skipped: v.array(statement),
    schemaDml: v.array(statement),
    segmentProblems: texts,
    blocking: v.array(diagnostic),
    custom: v.array(
      object({
        path: text,
        status: oneOf("undelivered", "dangling"),
        migration: optional(text),
      }),
    ),
    platform: v.array(
      object({
        kind: oneOf("default privileges", "default grant", "extension"),
        sql: text,
      }),
    ),
    proof: optional(proof),
    file: optional(text),
    files: optional(texts),
  }),
);

export const dbSeed: v.GenericSchema = either(
  planned({ file: text }),
  object({
    file: text,
    files: fileChanges,
    tables: count,
    applied: flag,
    listed: flag,
  }),
  object({ tenant: text, applied: flag, tenants: texts }),
  object({
    modules: texts,
    tenants: texts,
    applied: flag,
    locale: optional(text),
  }),
  object({
    summary: text,
    statements: count,
    estimatedRows: count,
    target: text,
    file: optional(text),
    applied: flag,
  }),
  upgradeNeeded,
);

export const dbBackfill: v.GenericSchema = either(
  object({
    column: text,
    from: optional(text),
    via: optional(text),
    key: optional(text),
    value: optional(v.union([v.string(), v.number(), v.boolean()])),
    dryRun: flag,
    pending: optional(count),
    remaining: count,
    filled: count,
    batches: count,
  }),
  object({
    column: text,
    array: text,
    match: text,
    action: oneOf("delete", "merge"),
    merge: optional(text),
    dryRun: flag,
    rows: count,
    elements: count,
    batches: count,
    remaining: count,
  }),
);

export const dbVerify: v.GenericSchema = object({
  tables: count,
  functions: count,
  issues: v.array(
    object({
      code: text,
      severity: text,
      table: optional(text),
      message: text,
    }),
  ),
  written: texts,
});

export const dbPartition: v.GenericSchema = object({
  schema: text,
  batchSize: count,
  dropOld: flag,
  dryRun: flag,
});

export const dbRows: v.GenericSchema = object({
  migrations: texts,
  current: texts,
  review: texts,
});

export const dbSquash: v.GenericSchema = object({
  removed: count,
  kept: texts,
  baseline: text,
  schemas: text,
  dryRun: flag,
});

export const dbReset: v.GenericSchema = object({
  mode: oneOf("template", "reset"),
  key: text,
  template: text,
  reason: optional(text),
  services: v.array(oneOf("rest", "auth", "storage", "realtime")),
  late: texts,
  restoredObjects: count,
  orphanObjects: count,
  timings,
});

export const templateSave: v.GenericSchema = object({
  template: text,
  key: text,
  dropped: texts,
  ms: number,
});

export const templateLs: v.GenericSchema = object({
  templates: v.array(
    object({
      name: text,
      key: optional(text),
      createdAt: optional(text),
      bytes: count,
    }),
  ),
});

export const templateDrop: v.GenericSchema = object({ dropped: texts });

export const dbTest: v.GenericSchema = object({
  files: v.array(
    object({
      file: text,
      ok: flag,
      ms: number,
      tests: count,
      shard: count,
      setup: flag,
      problem: optional(text),
    }),
  ),
  shards: count,
  source: text,
  failed: count,
  tests: count,
  timings,
});

export const baselineBuild: v.GenericSchema = object({
  key: text,
  dir: text,
  cached: flag,
  withSeed: flag,
  timings,
  tables: count,
  seedTables: count,
  objects: count,
  verified: flag,
});

export const baselineApply: v.GenericSchema = object({
  mode: oneOf("baseline", "replay"),
  reason: optional(text),
  key: optional(text),
  pending: texts,
  seed: oneOf("snapshot", "files", "none"),
  timings,
});

export const baselineVerify: v.GenericSchema = object({
  key: text,
  schemaActions: count,
  fingerprintMatches: flag,
  mismatchedCounts: texts,
});

export const workflowsPrune: v.GenericSchema = object({
  olderThan: text,
  statuses: texts,
  dryRun: flag,
  pending: optional(count),
  deleted: count,
});
