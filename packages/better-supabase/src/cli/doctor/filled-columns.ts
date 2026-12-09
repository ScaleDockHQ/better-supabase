import type { ResolvedExtensions } from "../../config/index.ts";
import type { FindingInput } from "./rules.ts";

import { applyCasing } from "../gen/model-types.ts";

/** The extension that fills a column, by its flag in the generated `Flags`. */
const FILLERS = {
  timestamps: "timestamps",
  actor: "actor",
  softDelete: "softDelete",
} as const;

type Flag = keyof typeof FILLERS;

interface ModelBlock {
  readonly key: string;
  readonly flags: Map<Flag, string>;
  readonly required: Map<string, number>;
}

const unquote = (name: string): string =>
  name.startsWith('"') ? name.slice(1, -1) : name;

const isFlag = (name: string): name is Flag => name in FILLERS;

/**
 * The models of a generated module, with the flags each carries and the Insert
 * columns it requires (with their 1-based lines).
 */
function modelBlocks(contents: string): ModelBlock[] {
  const lines = contents.split("\n");
  const start = lines.indexOf("export type Models = {");

  if (start === -1) {
    return [];
  }

  const blocks: ModelBlock[] = [];
  let current: ModelBlock | undefined;
  let section: "Insert" | "Flags" | undefined;

  for (let index = start + 1; index < lines.length; index += 1) {
    const line = lines[index]!;

    if (line === "};") {
      break;
    }

    const table = /^ {2}("[^"]+"|[\w$]+): \{$/u.exec(line);

    if (table) {
      current = {
        key: unquote(table[1]!),
        flags: new Map(),
        required: new Map(),
      };
      blocks.push(current);
      continue;
    }

    const opened = /^ {4}(Insert|Flags): \{$/u.exec(line);

    if (opened) {
      section = opened[1] === "Insert" ? "Insert" : "Flags";
      continue;
    }

    if (line === "    };") {
      section = undefined;
      continue;
    }

    const entry = /^ {6}("[^"]+"|[\w$]+)(\??): (.+);$/u.exec(line);

    if (!current || !entry) {
      continue;
    }

    const name = unquote(entry[1]!);

    if (section === "Insert" && entry[2] === "" && entry[3] !== "never") {
      current.required.set(name, index + 1);
    } else if (section === "Flags" && isFlag(name)) {
      current.flags.set(name, entry[3]!);
    }
  }

  return blocks;
}

/** The app names a filled column may have, from its database name. */
function namesOf(db: string): string[] {
  return [...new Set([db, applyCasing(db, "camel")])];
}

/**
 * Insert columns a generated module still requires although a repository
 * extension fills them (BS303). The extension refuses a value unless the call
 * passes `{ override: true }`, so a type that requires one sends the caller
 * into a runtime `invalid_request`. A module from this release leaves them
 * optional; one from an earlier release still has them on views and under
 * `stamp: "trigger"`.
 */
export function requiredFilledColumns(
  file: { readonly path: string },
  contents: string | undefined,
  extensions: ResolvedExtensions,
): FindingInput[] {
  const { path } = file;

  if (contents === undefined) {
    return [];
  }

  const filledBy = (flag: Flag, value: string): string[] => {
    switch (flag) {
      case "timestamps": {
        const columns = extensions.timestamps;

        return columns
          ? [columns.createdAt, columns.updatedAt].flatMap(namesOf)
          : [];
      }

      case "actor": {
        const columns = extensions.actor;

        return columns
          ? [
              columns.createdBy,
              columns.updatedBy,
              columns.impersonatedBy,
            ].flatMap(namesOf)
          : [];
      }

      case "softDelete": {
        return [unquote(value)];
      }

      default: {
        const exhaustive: never = flag;

        return exhaustive;
      }
    }
  };

  return modelBlocks(contents).flatMap(({ key, flags, required }) =>
    [...flags].flatMap(([flag, value]) =>
      filledBy(flag, value).flatMap((column) => {
        const line = required.get(column);

        return line === undefined
          ? []
          : [
              {
                message: `${path}: the Insert type of ${key} requires ${column}, which the ${FILLERS[flag]}() extension fills. A create or upsert that passes it fails with invalid_request unless it passes { override: true }. Run \`better-supabase gen\`, then drop the value from those calls or pass { override: true } where it is meant.`,
                target: `${key}.${column}`,
                location: { file: path, line },
              },
            ];
      }),
    ),
  );
}
