import * as v from "valibot";

import { flag, object, oneOf, optional, text, texts } from "./shared.ts";

const level = oneOf("forbidden", "consent", "permitted");

/** What a database records about how it may change. */
export const databasePolicy: v.GenericSchema = object({
  recorded: flag,
  change: v.array(oneOf("migrate", "reconcile")),
  dataLoss: level,
  accessWidening: level,
  updatedAt: optional(text),
  updatedBy: optional(text),
});

const state = { policy: databasePolicy, installed: flag, enforced: flag };

export const show: v.GenericSchema = object(state);

export const set: v.GenericSchema = object({
  ...state,
  previous: databasePolicy,
  loosened: texts,
});
