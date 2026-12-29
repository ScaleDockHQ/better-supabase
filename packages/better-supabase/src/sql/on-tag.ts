import type { BsbTag } from "./bsb-tags.ts";
import type { ON_KEYS as ATTACHMENTS_ON_KEYS } from "./modules/attachments-names.ts";
import type { ON_KEYS as PIPELINES_ON_KEYS } from "./modules/pipelines-bindings.ts";

import { SUBJECT_TYPE_PATTERN } from "../core/subject-type.ts";

/**
 * How an `on=<block>` tag argument becomes a value of the
 * `blocks.<block>.on.<type>` entry (ADR 1358): `text` takes `key=value`, `flag`
 * a bare key or `key=true` and `key=false`, `list` a comma list, `keys` one
 * `key.<name>=value` argument per name, and `tenant` a column or `false`.
 */
export type OnKeyKind = "text" | "flag" | "list" | "keys" | "tenant";

/**
 * The keys every block's `on` entry takes (`subjectsOption`). `table` is left
 * out: the tagged table is the entry's table.
 */
const BASE_ON_KEYS: Readonly<Record<string, OnKeyKind>> = {
  id: "text",
  idType: "text",
  tenant: "tenant",
  permission: "text",
  cascade: "flag",
};

const ATTACHMENTS = {
  bucket: "text",
  allowedMimeTypes: "list",
  permissions: "keys",
  scope: "text",
  upload: "text",
} as const satisfies Record<(typeof ATTACHMENTS_ON_KEYS)[number], OnKeyKind>;

const PIPELINES = {
  stage: "text",
  pipeline: "text",
  enteredAt: "text",
  amount: "text",
  currency: "text",
  probability: "text",
  owner: "text",
  scope: "text",
  variant: "text",
  categories: "keys",
} as const satisfies Record<(typeof PIPELINES_ON_KEYS)[number], OnKeyKind>;

/**
 * The keys a block's `on` entry takes besides the base keys, with their kind. A
 * block that is not listed takes the base keys only, so a tag never guesses the
 * type of a key the block reads.
 */
export const BLOCK_ON_KEYS: Readonly<
  Record<string, Readonly<Record<string, OnKeyKind>>>
> = { attachments: ATTACHMENTS, pipelines: PIPELINES };

/** One `on=<block>` tag, read into the entry the config would hold. */
export interface OnTag {
  readonly block: string;
  /** `type=`: the record type, when the table's own type is not meant. */
  readonly type?: string;
  readonly entry: Readonly<Record<string, unknown>>;
}

const PREFIX = "on=";

/**
 * Whether two table names a config can hold name the same table: an unqualified
 * name is in `public`.
 */
export function sameTable(left: string, right: string): boolean {
  const qualify = (name: string): string =>
    name.includes(".") ? name : `public.${name}`;

  return qualify(left) === qualify(right);
}

/** The block an `on=<block>` tag names, or `undefined` for another tag. */
export function onTagBlock(tag: BsbTag): string | undefined {
  return tag.name.startsWith(PREFIX) && tag.name.length > PREFIX.length
    ? tag.name.slice(PREFIX.length)
    : undefined;
}

const camel = (key: string): string =>
  key.replaceAll(/-([a-z0-9])/gu, (_, char: string) => char.toUpperCase());

function kebab(key: string): string {
  return key.replaceAll(/[A-Z]/gu, (char) => `-${char.toLowerCase()}`);
}

function valueOf(
  kind: Exclude<OnKeyKind, "keys">,
  block: string,
  raw: string,
  value: string | true,
): unknown {
  const at = `on=${block}: ${raw}`;

  switch (kind) {
    case "flag": {
      if (value === true || value === "true") {
        return true;
      }

      if (value === "false") {
        return false;
      }

      throw new TypeError(`${at} is a flag: write ${raw} or ${raw}=false`);
    }

    case "text": {
      if (value === true || value === "") {
        throw new TypeError(`${at} needs a value: ${raw}=<value>`);
      }

      return value;
    }

    case "list": {
      const items =
        value === true
          ? []
          : value
              .split(",")
              .map((item) => item.trim())
              .filter((item) => item !== "");

      if (items.length === 0) {
        throw new TypeError(`${at} needs a comma list: ${raw}=<a>,<b>`);
      }

      return items;
    }

    case "tenant": {
      if (value === "false") {
        return false;
      }

      if (value === true || value === "") {
        throw new TypeError(`${at} needs a column, or false for no tenant`);
      }

      return value;
    }

    default: {
      const unknown: never = kind;

      throw new TypeError(`Unknown on key kind ${String(unknown)}`);
    }
  }
}

/**
 * Reads the arguments of one `on=<block>` tag into the `on.<type>` entry the
 * config would hold: kebab-case keys become camelCase, `permissions.read=x`
 * nests. Throws with the reason when the block does not take a key or a value
 * has the wrong form, so the whole tag is ignored and doctor reports it
 * (BS703).
 */
export function onTagEntry(
  block: string,
  args: Readonly<Record<string, string | true>>,
): OnTag {
  const kinds: Readonly<Record<string, OnKeyKind>> = {
    ...BASE_ON_KEYS,
    ...BLOCK_ON_KEYS[block],
  };

  const entry: Record<string, unknown> = {};
  let type: string | undefined;

  for (const [raw, value] of Object.entries(args)) {
    if (raw === "type") {
      if (typeof value !== "string" || !SUBJECT_TYPE_PATTERN.test(value)) {
        throw new TypeError(
          `on=${block}: type= needs a record type of lowercase letters, digits, hyphens and underscores`,
        );
      }

      type = value;
      continue;
    }

    const [head = "", ...rest] = raw.split(".");
    const key = camel(head);
    const kind = kinds[key];

    if (kind === undefined) {
      throw new TypeError(
        `on=${block}: ${raw} is not an option. Options: ${["type", ...Object.keys(kinds).map(kebab)].join(", ")}`,
      );
    }

    if (kind === "keys") {
      const [name, ...more] = rest;

      if (
        name === undefined ||
        name === "" ||
        more.length > 0 ||
        typeof value !== "string" ||
        value === ""
      ) {
        throw new TypeError(
          `on=${block}: write ${head}.<name>=<value>, one argument per name`,
        );
      }

      const current = entry[key];

      entry[key] = {
        ...(typeof current === "object" && current !== null ? current : {}),
        [name]: value,
      };

      continue;
    }

    if (rest.length > 0) {
      throw new TypeError(`on=${block}: ${head} takes no .<name>`);
    }

    entry[key] = valueOf(kind, block, raw, value);
  }

  return { block, ...(type === undefined ? {} : { type }), entry };
}
