import * as v from "valibot";

import {
  count,
  either,
  fileChanges,
  flag,
  object,
  oneOf,
  optional,
  planned,
  text,
  textMap,
  texts,
} from "./shared.ts";

export const devEnv: v.GenericSchema = either(
  object({ values: textMap }),
  planned({ file: text, keys: texts }),
  object({ file: text, keys: texts }),
  object({ file: text, files: fileChanges, keys: texts, warnings: texts }),
);

export const devRun: v.GenericSchema = object({
  command: texts,
  keys: texts,
  warnings: texts,
  stale: v.array(object({ variable: text, shell: text, stack: text })),
});

export const devKeys: v.GenericSchema = object({
  file: text,
  files: fileChanges,
  kid: optional(text),
  created: flag,
  kept: optional(count),
  configured: optional(flag),
  gitignored: optional(flag),
});

const stack = object({
  id: text,
  projectRoot: text,
  name: text,
  branch: text,
  runtime: text,
  running: flag,
  worktreeExists: flag,
  branchExists: optional(flag),
  current: flag,
  ownProject: flag,
  segments: count,
});

export const stackLs: v.GenericSchema = object({
  stacks: v.array(stack),
  sharedMemory: object({
    supported: flag,
    used: count,
    limit: optional(count),
    unattributed: count,
  }),
});

export const stackPrune: v.GenericSchema = object({
  actions: v.array(
    object({
      id: text,
      action: oneOf("destroy", "stop"),
      reason: oneOf("worktree-missing", "branch-deleted", "idle"),
    }),
  ),
  otherProjects: optional(texts),
  emptyFolders: optional(count),
  dryRun: optional(flag),
});
