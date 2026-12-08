import type { DoctorContext, FindingInput, Rule } from "./rules.ts";

import { modulePermissionKeys } from "../../sql/index.ts";
import { moduleFiles } from "./module-files.ts";
import { workflowOf } from "./shared.ts";

const OBJECT_HEADER =
  /^create\s+(?:or\s+replace\s+)?(?:function\s+([\w."]+)|policy\s+("[^"]+"|\w+)\s+on\s+([\w."]+))/gimu;

const LITERAL = /'((?:[^']|'')*)'/gu;

/**
 * The permission keys the app's blocks can check: the keys the blocks resolve,
 * the provider's `actionKeys.blocks` and the keys the config names. A string
 * literal is read as a checked key only when it is one of these.
 */
function knownKeys(context: DoctorContext): Set<string> {
  const { config } = context;
  const keys = new Set<string>();

  try {
    for (const entry of modulePermissionKeys(
      config.blocks,
      config.blockNames,
      config.subjects,
      config.authorization?.actionKeys,
    )) {
      keys.add(entry.key);
    }
  } catch {
    // BS411 and BS304 report a config the blocks can't resolve.
  }

  for (const actions of Object.values(
    config.authorization?.actionKeys?.blocks ?? {},
  )) {
    for (const key of Object.values(actions)) {
      keys.add(key);
    }
  }

  for (const entry of Object.values(config.blocks)) {
    for (const key of Object.values(entry?.permissions ?? {})) {
      if (typeof key === "string") {
        keys.add(key);
      }
    }
  }

  return keys;
}

/**
 * The known keys each function and policy in `sql` names, by object. Overloads
 * of one function share an entry.
 */
export function checkedKeys(
  sql: string,
  known: ReadonlySet<string>,
): Map<string, Set<string>> {
  const objects = new Map<string, Set<string>>();
  const headers = [...sql.matchAll(OBJECT_HEADER)];

  for (const [index, header] of headers.entries()) {
    const end = headers[index + 1]?.index ?? sql.length;
    const body = sql.slice(header.index, end);

    const label =
      header[1] === undefined
        ? `policy ${String(header[2])} on ${String(header[3])}`
        : `function ${header[1]}`;

    const keys = objects.get(label) ?? new Set<string>();

    for (const [, literal] of body.matchAll(LITERAL)) {
      const value = literal?.replaceAll("''", "'");

      if (value !== undefined && known.has(value)) {
        keys.add(value);
      }
    }

    objects.set(label, keys);
  }

  return objects;
}

const listed = (keys: readonly string[]): string =>
  keys.length === 0 ? "no key" : keys.map((key) => `"${key}"`).join(", ");

/**
 * The functions and policies whose checked permission keys differ between the
 * installed block SQL and this release's render (BS251).
 */
async function keyChanges(context: DoctorContext): Promise<FindingInput[]> {
  const known = knownKeys(context);

  if (known.size === 0) {
    return [];
  }

  const findings: FindingInput[] = [];
  const seen = new Set<string>();

  const next =
    workflowOf(context) === "migrations"
      ? "`better-supabase upgrade`"
      : "`better-supabase upgrade` or `gen`";

  for (const { file, path, current } of await moduleFiles(context)) {
    if (file.kind === "test" || current === undefined) {
      continue;
    }

    const before = checkedKeys(current, known);

    for (const [object, keys] of checkedKeys(file.contents, known)) {
      const old = before.get(object);
      const target = `${path}:${object}`;

      if (old === undefined || seen.has(target)) {
        continue;
      }

      const today = [...old].toSorted();
      const after = [...keys].toSorted();

      if (today.join("\n") === after.join("\n")) {
        continue;
      }

      seen.add(target);
      findings.push({
        message: `${object} in ${path} (${file.instance ?? file.module}) checks ${listed(today)} today and will check ${listed(after)} after ${next}. Grant the new key to the roles that should keep this action, or set \`blocks.${file.instance ?? file.module}.permissions\` to keep the old key.`,
        target,
        location: { file: path, line: 1 },
      });
    }
  }

  return findings;
}

export const KEY_CHANGE_RULE: Rule = {
  code: "BS251",
  severity: "warning",
  title: "A block function will check another permission key",
  description:
    "The installed block SQL and this release's render name different permission keys in one function or policy, so the next `upgrade` or `gen` changes who passes that check. Doctor compares the block files on disk (or the latest module migration under the migrations workflow) with the render, without a database, and reads as keys only the string literals that are permission keys of the installed blocks, the provider's `actionKeys.blocks` or the config. It reports each function or policy with the keys it checks today and the keys it will check. Since 0.103.0 a block action without a key in `blocks.<name>.permissions` checks the provider's `actionKeys.blocks` key before the block's own fallback, so an app with a provider sees this once after upgrading. Grant the new key to the roles that should keep the action, or set the old key in the config to keep it.",
  check: keyChanges,
};
