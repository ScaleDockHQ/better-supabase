import * as v from "valibot";

import type { Entries } from "./shared.ts";

import {
  either,
  fileChanges,
  flag,
  object,
  oneOf,
  open,
  optional,
  planned,
  published,
  text,
  texts,
  count,
  number,
  upgradeNeeded,
} from "./shared.ts";

export const login: v.GenericSchema = either(
  object({ email: text, expiresAt: number }),
  upgradeNeeded,
);

export const logout: v.GenericSchema = object({ loggedIn: v.literal(false) });

export const whoami: v.GenericSchema = either(
  object({ email: text, plan: text }),
  upgradeNeeded,
);

const existingProject = object({
  migrations: count,
  schemaFiles: count,
  tables: texts,
});

export const init: v.GenericSchema = object({
  frameworks: optional(texts),
  package: optional(text),
  integrations: optional(texts),
  // A preset's name or code, or the fields of one built from flags.
  preset: optional(either(text, open)),
  existing: optional(existingProject),
  snapshotTables: optional(count),
  files: fileChanges,
  hints: optional(texts),
  upToDate: optional(flag),
});

const moduleUpgrade = object({ module: text, from: count, to: count });

const driftKinds = object({ subjects: texts, search: texts, other: texts });

/** What rewriting or checking the module files prints. */
export const syncData: v.GenericSchema = either(
  planned({ blocks: texts }),
  object({ blocks: texts, drift: optional(driftKinds) }),
  object({ stale: texts }),
);

const dataMigration = object({
  file: optional(text),
  wrote: flag,
  pending: optional(count),
  files: optional(fileChanges),
});

const addedModules = object({
  added: texts,
  pulledIn: texts,
  untracked: texts,
});

const addBlocks = object({
  blocks: texts,
  modules: addedModules,
  clients: texts,
  glue: optional(text),
  wiring: object({
    env: texts,
    providers: texts,
    workers: texts,
    actions: texts,
    schedules: texts,
    files: texts,
  }),
});

const addIntegrations = object({
  integrations: texts,
  files: fileChanges,
  packages: texts,
  unlisted: texts,
});

const columnMatch = object({
  logical: text,
  column: v.nullable(v.string()),
  by: oneOf("name", "alias", "missing", "added"),
  adds: optional(text),
});

const tableMatch = object({
  logical: text,
  table: v.nullable(v.string()),
  columns: v.array(columnMatch),
});

const adoptEntries = {
  block: text,
  entry: open,
  tables: v.array(tableMatch),
  errors: texts,
  warnings: texts,
  written: flag,
};

const presetEntries = {
  file: text,
  adopted: open,
  contents: text,
  written: flag,
};

export const add: v.GenericSchema = either(
  addBlocks,
  addIntegrations,
  object(adoptEntries),
  planned(adoptEntries),
  object(presetEntries),
  planned(presetEntries),
  object({
    file: text,
    written: v.literal(false),
    refused: v.record(v.string(), texts),
  }),
  dataMigration,
);

export const remove: v.GenericSchema = either(
  object({ blocks: texts, removed: texts }),
  planned({ blocks: texts, removed: texts }),
);

export const table: v.GenericSchema = planned({
  table: text,
  feature: text,
  enabled: flag,
});

export const migrateSchemaFirst: v.GenericSchema = either(
  object({ tables: texts, files: v.pipe(texts, v.length(0)) }),
  planned({ tables: texts }),
);

const upgradeData = object({
  upgrades: v.array(moduleUpgrade),
  renames: optional(texts),
  stale: texts,
  problems: optional(texts),
  adopted: optional(texts),
});

const layoutEntry = object({
  identity: text,
  kind: text,
  schema: text,
  change: oneOf("added", "removed", "changed", "moved"),
  beforePath: optional(text),
  afterPath: optional(text),
  reason: text,
});

const fileOwnership = object({
  created: texts,
  updated: texts,
  unchanged: texts,
  removed: texts,
  unmanaged: texts,
});

const appliedPlan = v.looseObject({
  mode: oneOf("write", "dry-run", "check"),
  changes: fileChanges,
  diffs: texts,
  drift: flag,
});

const layoutConversion = object({
  targetLayout: text,
  classification: fileOwnership,
  report: object({
    files: fileOwnership,
    objects: v.array(layoutEntry),
    grants: v.array(layoutEntry),
    indexes: v.array(layoutEntry),
    dependencies: v.array(
      object({
        identity: text,
        change: oneOf("added", "removed"),
        dependency: text,
        reason: text,
      }),
    ),
    equivalent: flag,
    reasons: texts,
  }),
  collisions: texts,
  edited: texts,
  safe: flag,
  applied: optional(appliedPlan),
});

export const upgrade: v.GenericSchema = either(
  upgradeData,
  object({ belowFloor: texts }),
  object({
    upgrade: optional(upgradeData),
    sync: optional(syncData),
    cache: object({ rendered: count }),
  }),
  layoutConversion,
  object({ targetLayout: text, safe: v.literal(true) }),
);

/** The fields every answer about a preset has. */
export const presetFields: Entries = {
  spec: text,
  preset: open,
  blocks: v.array(
    object({
      name: text,
      title: text,
      category: text,
      selected: flag,
      requiredBy: texts,
      reason: text,
    }),
  ),
  integrations: v.array(object({ from: text, to: text })),
  conflicts: v.array(
    object({ block: optional(text), field: optional(text), reason: text }),
  ),
};

export const config: v.GenericSchema = either(
  object({
    file: v.nullable(v.string()),
    environment: v.nullable(v.string()),
    config: open,
  }),
  object({ preset: v.null() }),
  object({ ...presetFields, added: texts, changed: texts }),
);

export const configActions: v.GenericSchema = published(
  "config-actions-v1.json",
);

export const configPolicies: v.GenericSchema = published(
  "config-policies-v1.json",
);

const operationMeta = object({
  risk: optional(oneOf("low", "medium", "high")),
  effects: optional(texts),
  title: optional(text),
});

export const configOperations: v.GenericSchema = object({
  version: v.literal(1),
  operations: v.array(
    object({
      name: text,
      operationKey: text,
      title: text,
      description: text,
      permission: optional(text),
      risk: optional(oneOf("low", "medium", "high")),
      effects: optional(texts),
      idempotent: flag,
      expectedVersion: flag,
      emits: texts,
      errors: texts,
      authorization: optional(
        object({
          permission: text,
          meta: optional(operationMeta),
          approval: optional(object({ steps: v.array(open) })),
        }),
      ),
    }),
  ),
});

/** Named, because a check holds the checks of the functions it calls. */
export const shareCheck: v.GenericSchema = object({
  name: text,
  reasons: texts,
  reads: texts,
  outside: texts,
  permissions: texts,
  forwardsTenant: v.array(count),
  listed: flag,
  calls: v.array(v.lazy(() => shareCheck)),
});

export const configFunctions: v.GenericSchema = either(
  published("config-functions-v1.json"),
  object({ version: v.literal(1), functions: v.array(shareCheck) }),
);

export const codemod: v.GenericSchema = either(
  object({
    codemod: text,
    dryRun: flag,
    changed: texts,
    files: texts,
    review: v.array(object({ file: text, line: count, message: text })),
  }),
  planned({ codemod: text }),
);
