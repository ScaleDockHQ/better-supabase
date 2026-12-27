import type * as v from "valibot";

import { count, flag, object, optional, text, texts } from "./shared.ts";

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
