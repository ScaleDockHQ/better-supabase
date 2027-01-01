import type { CommandHelpData } from "../core/parse.ts";

import { GEN_TASKS } from "../../config/names.ts";
import { EMITS, SAVE_SNAPSHOT_ARGS, SOURCE_ARGS } from "./shared-args.ts";

const ONLY_DESCRIPTION: string = `Tasks to run: ${GEN_TASKS.join(", ")}. Defaults to gen.tasks, or every task the config sets up. With --metadata, the one file to print: ${EMITS.join(", ")}`;

export const GEN_OWN_ARGS: {
  readonly metadata: {
    readonly type: "string";
    readonly description: string;
    readonly valueHint: string;
  };
  readonly only: {
    readonly type: "string";
    readonly description: string;
    readonly valueHint: string;
  };
  readonly check: { readonly type: "boolean"; readonly description: string };
  readonly "dry-run": {
    readonly type: "boolean";
    readonly description: string;
  };
  readonly offline: { readonly type: "boolean"; readonly description: string };
  readonly force: { readonly type: "boolean"; readonly description: string };
} = {
  metadata: {
    type: "string",
    description:
      "Read a GeneratorMetadata document (- for stdin) and print one file on stdout",
    valueHint: "path|-",
  },
  only: { type: "string", description: ONLY_DESCRIPTION, valueHint: "list" },
  check: {
    type: "boolean",
    description: "Fail when a generated file is out of date",
  },
  "dry-run": {
    type: "boolean",
    description: "Print what would change and write nothing",
  },
  offline: {
    type: "boolean",
    description:
      "Never connect: read a saved snapshot (--snapshot or database.source.snapshot) or the SQL files (database.source.sql), and fail without either",
  },
  force: {
    type: "boolean",
    description:
      "Overwrite a file at a generated path that the CLI did not write",
  },
};

export const GEN_LISTS = ["only"] as const;

export const genHelp: CommandHelpData = {
  args: { ...GEN_OWN_ARGS, ...SAVE_SNAPSHOT_ARGS, ...SOURCE_ARGS },
  lists: GEN_LISTS,
};
