import * as v from "valibot";

import { presetFields } from "./setup.ts";
import {
  count,
  either,
  flag,
  object,
  oneOf,
  optional,
  planned,
  text,
  textMap,
  texts,
} from "./shared.ts";

const block = object({
  name: text,
  title: text,
  description: text,
  category: text,
  requires: texts,
  integrates: texts,
  modes: texts,
  client: v.nullable(v.string()),
  page: text,
});

export const blocksList: v.GenericSchema = either(
  object({ blocks: v.array(block) }),
  object(presetFields),
  object({
    modules: v.array(
      object({
        name: text,
        description: text,
        installed: flag,
        tracked: flag,
        custom: flag,
        requires: texts,
      }),
    ),
  }),
);

const glue = object({
  name: text,
  title: text,
  blocks: texts,
  frameworks: texts,
  platforms: texts,
  targets: texts,
  envVars: optional(texts),
  preset: optional(text),
});

export const blocksView: v.GenericSchema = either(
  object({ block, glue: v.array(glue) }),
  object({ module: text, custom: flag, sql: optional(text) }),
);

export const blocksSearch: v.GenericSchema = object({ blocks: v.array(block) });

export const automationsList: v.GenericSchema = object({
  automations: v.array(
    object({
      key: text,
      name: text,
      trigger: text,
      subjectType: text,
      actions: texts,
      enabled: flag,
      requires: texts,
      block: text,
      source: optional(text),
      actionInfo: v.array(
        object({
          kind: text,
          title: optional(text),
          description: optional(text),
          shippedBy: optional(text),
        }),
      ),
    }),
  ),
});

const version = v.nullable(v.string());

export const skillsList: v.GenericSchema = object({
  skills: v.array(
    object({
      name: text,
      description: text,
      version,
      installed: v.array(
        object({ agent: text, path: text, version, current: flag }),
      ),
    }),
  ),
});

export const skillsInstall: v.GenericSchema = planned({
  agents: texts,
  skills: v.array(
    object({
      name: text,
      agent: text,
      path: text,
      status: oneOf("added", "updated", "unchanged", "removed", "kept"),
      from: version,
      to: version,
    }),
  ),
});

export const skillsSteps: v.GenericSchema = object({
  from: text,
  to: text,
  steps: v.array(
    object({
      from: text,
      to: text,
      breaking: textMap,
      codemods: texts,
      file: text,
    }),
  ),
});

/** `count` stands in for the list when the run prints text. */
export const codes: v.GenericSchema = either(
  object({ codes: v.array(object({ code: text, message: optional(text) })) }),
  object({ count }),
);

export const completion: v.GenericSchema = object({
  shell: text,
  script: text,
});

export const cachePurge: v.GenericSchema = object({
  cache: object({ folder: text, removed: texts, bytes: count }),
  outcome: oneOf("planned", "unchanged", "removed"),
});
