import * as v from "valibot";

import { dbSeed } from "./database.ts";
import { devEnv } from "./local.ts";
import { syncData } from "./setup.ts";
import {
  count,
  either,
  fileChanges,
  flag,
  object,
  optional,
  planned,
  published,
  text,
  texts,
  textMap,
} from "./shared.ts";

const types = object({
  tables: count,
  written: texts,
  files: fileChanges,
  warnings: texts,
});

const typesCheck = object({
  upToDate: flag,
  stale: texts,
  leftovers: texts,
  warnings: texts,
});

export const genApi: v.GenericSchema = planned({
  entities: v.array(object({ entity: text, path: text, operations: texts })),
});

export const powersyncStreams: v.GenericSchema = planned({
  instances: texts,
  tables: v.record(v.string(), texts),
  children: texts,
  packs: v.record(v.string(), textMap),
});

export const spec: v.GenericSchema = published("spec-manifest-v1.json");

export const doctor: v.GenericSchema = either(
  published("doctor-report-v1.json"),
  object({ baseline: text, entries: count }),
  object({ out: text, errors: count, warnings: count }),
);

/** What one task of `gen` prints, whether it ran alone or with others. */
export const task: v.GenericSchema = either(
  types,
  typesCheck,
  syncData,
  powersyncStreams,
  spec,
  dbSeed,
  devEnv,
);

/**
 * One task prints its own data, several print each under its name, and
 * `--save-snapshot` prints how many tables it read. `dev` prints one document
 * of this shape per change.
 */
export const gen: v.GenericSchema = either(
  task,
  object({
    tasks: v.record(v.string(), object({ code: count, data: optional(task) })),
  }),
  planned({ tables: count }),
);
