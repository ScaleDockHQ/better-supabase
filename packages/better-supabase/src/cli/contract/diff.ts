import type { Contract } from "../../index.ts";
import type { ContractObjects } from "./document.ts";

import { canonicalJson } from "../../core/canonical-json.ts";
import { byCodePoint } from "../compare.ts";

/** Entries that only one side has, and entries whose content differs. */
export interface EntryDiff {
  readonly added: readonly string[];
  readonly removed: readonly string[];
  readonly changed: readonly string[];
}

export interface ContractDiff {
  readonly equal: boolean;
  /** Database objects, when both sides have their object hashes. */
  readonly objects?: EntryDiff;
  /** What the client reads: `tables.notes`, `functions.search`, `casing`. */
  readonly schema: EntryDiff;
}

/** Compares two records of labels and content. */
export function diffEntries(
  from: Readonly<Record<string, string>>,
  to: Readonly<Record<string, string>>,
): EntryDiff {
  const added: string[] = [];
  const removed: string[] = [];
  const changed: string[] = [];

  for (const label of [
    ...new Set([...Object.keys(from), ...Object.keys(to)]),
  ].toSorted(byCodePoint)) {
    if (!Object.hasOwn(from, label)) {
      added.push(label);
    } else if (!Object.hasOwn(to, label)) {
      removed.push(label);
    } else if (from[label] !== to[label]) {
      changed.push(label);
    }
  }

  return { added, removed, changed };
}

/** Sections of the schema that hold named entries, listed entry by entry. */
const NAMED = ["tables", "functions", "enums", "buckets", "topics"] as const;

const isNamed = (key: string): boolean => NAMED.some((name) => name === key);

function schemaEntries(schema: Contract["schema"]): Record<string, string> {
  const entries: Record<string, string> = {};

  for (const [section, value] of Object.entries(schema)) {
    if (isNamed(section) && typeof value === "object") {
      for (const [name, entry] of Object.entries(value)) {
        entries[`${section}.${name}`] = canonicalJson(entry);
      }
    } else {
      entries[section] = canonicalJson(value);
    }
  }

  return entries;
}

export function diffContracts(
  from: { readonly contract: Contract; readonly objects?: ContractObjects },
  to: { readonly contract: Contract; readonly objects?: ContractObjects },
): ContractDiff {
  return {
    equal: from.contract.hash === to.contract.hash,
    ...(from.objects === undefined || to.objects === undefined
      ? {}
      : { objects: diffEntries(from.objects.objects, to.objects.objects) }),
    schema: diffEntries(
      schemaEntries(from.contract.schema),
      schemaEntries(to.contract.schema),
    ),
  };
}

export const isEmptyDiff = (diff: EntryDiff): boolean =>
  diff.added.length + diff.removed.length + diff.changed.length === 0;

/** `+ table public.notes` lines, in the order git prints a status. */
export const diffLines = (diff: EntryDiff): string[] => [
  ...diff.added.map((label) => `  + ${label}`),
  ...diff.removed.map((label) => `  - ${label}`),
  ...diff.changed.map((label) => `  ~ ${label}`),
];
