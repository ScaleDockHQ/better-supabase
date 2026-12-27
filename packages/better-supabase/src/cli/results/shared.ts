/**
 * The valibot pieces the result schemas share. The schemas in this folder
 * describe the `data` each command prints under `--json`;
 * `scripts/gen-cli-data-schemas.ts` renders them to `schemas/cli-data/` and the
 * test setup checks every result a test prints against them. No command imports
 * them, so they cost the CLI nothing at startup.
 */
import * as v from "valibot";

/** One field of a strict object. */
type Entry = v.GenericSchema | v.OptionalSchema<v.GenericSchema, undefined>;

export type Entries = Readonly<Record<string, Entry>>;

export const text: v.GenericSchema<string> = v.string();

export const flag: v.GenericSchema<boolean> = v.boolean();

/** A count, a size in bytes or a duration rounded to milliseconds. */
export const count: v.GenericSchema<number> = v.pipe(v.number(), v.integer());

export const number: v.GenericSchema<number> = v.number();

export const texts: v.GenericSchema<string[]> = v.array(v.string());

export const textMap: v.GenericSchema<Record<string, string>> = v.record(
  v.string(),
  v.string(),
);

/** Milliseconds by step name. */
export const timings: v.GenericSchema<Record<string, number>> = v.record(
  v.string(),
  v.number(),
);

/** An object whose fields belong to something else, such as a config entry. */
export const open: v.GenericSchema = v.looseObject({});

export const optional = (
  schema: v.GenericSchema,
): v.OptionalSchema<v.GenericSchema, undefined> => v.optional(schema);

export const oneOf = (...values: readonly string[]): v.GenericSchema<string> =>
  v.picklist(values);

export const object = (entries: Entries): v.GenericSchema =>
  v.strictObject(entries);

/** The answers of a command whose modes print different data. */
export const either = (
  ...schemas: readonly v.GenericSchema[]
): v.GenericSchema => v.union(schemas);

export const fileChange: v.GenericSchema = object({
  file: text,
  outcome: oneOf("create", "update", "unchanged", "skip", "remove"),
  note: optional(text),
  reason: optional(text),
  owner: optional(text),
});

export const fileChanges: v.GenericSchema = v.array(fileChange);

/**
 * What `planResult` prints: the command's own fields, every file of the plan,
 * and `upToDate` under `--check` and `--dry-run`.
 */
export const planned = (entries: Entries = {}): v.GenericSchema =>
  object({ ...entries, files: fileChanges, upToDate: optional(flag) });

/** Why a cloud command was refused by the plan of the account. */
export const upgradeNeeded: v.GenericSchema = object({
  upgrade: optional(text),
});

/** Schemas published as files of their own, by the schema that stands for them. */
const PUBLISHED = new Map<v.GenericSchema, string>();

/**
 * Data that `schemas/<file>` describes. The rendered schema refers to that
 * file, so the two can't drift.
 */
export function published(file: string): v.GenericSchema {
  const schema: v.GenericSchema = v.unknown();
  PUBLISHED.set(schema, file);

  return schema;
}

export const publishedFile = (schema: object): string | undefined =>
  [...PUBLISHED].find(([entry]) => entry === schema)?.[1];
