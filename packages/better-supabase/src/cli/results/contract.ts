import * as v from "valibot";

import { count, flag, object, oneOf, optional, text, texts } from "./shared.ts";

export const show: v.GenericSchema = object({
  file: text,
  hash: text,
  storage: text,
  tables: count,
  functions: count,
  enums: count,
  objects: optional(count),
});

const entries = object({ added: texts, removed: texts, changed: texts });

const side = object({ hash: text, storage: text });

export const diff: v.GenericSchema = object({
  equal: flag,
  objects: optional(entries),
  schema: entries,
  from: side,
  to: side,
});

export const verify: v.GenericSchema = object({
  status: oneOf("match", "mismatch", "drift", "unsigned"),
  contract: text,
  database: text,
  signature: optional(object({ storage: text, signedAt: text })),
  objects: optional(entries),
  pending: optional(texts),
});

export const sign: v.GenericSchema = object({ storage: text });

export const stamp: v.GenericSchema = object({
  file: text,
  from: optional(text),
  to: text,
});

export const pending: v.GenericSchema = object({
  signature: text,
  pending: v.array(
    object({
      path: text,
      stamp: optional(object({ from: optional(text), to: text })),
    }),
  ),
});
