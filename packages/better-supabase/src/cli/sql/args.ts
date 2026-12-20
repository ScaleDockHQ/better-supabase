import type { CliOptions } from "../core/command.ts";

/** Every flag a `sql` subcommand takes; each subcommand declares its own subset. */
export const SQL_ARGS = {
  check: {
    type: "boolean",
    description:
      "With sync: fail when a file is stale. With upgrade: fail when a module is behind",
  },
  "tests-dir": {
    type: "string",
    description:
      "Where the pgtap module goes. Defaults to database.sql.testsDir",
    valueHint: "dir",
  },
  "dry-run": { type: "boolean", description: "Show what would be written" },
  plan: {
    type: "boolean",
    description:
      "With upgrade: write nothing and list each step with the tables of your own it alters",
  },
  force: {
    type: "boolean",
    description: "Overwrite or remove block files that were edited by hand",
  },
  preserve: {
    type: "string",
    description:
      "Leave this hand-edited block file in place and write the new render beside it as .new",
    valueHint: "file",
  },
  "no-cache": {
    type: "boolean",
    description:
      "Render every module again instead of reading the render cache",
  },
  "allow-hook-overlap": {
    type: "boolean",
    description:
      "Write modules whose claim the authorization provider's hook already writes",
  },
  layout: {
    type: "string",
    description:
      "Convert declarative SQL layout to flat or structured (use --dry-run or --plan to preview)",
    valueHint: "flat|structured",
  },
} as const;

export type SqlFlags = CliOptions<typeof SQL_ARGS>;
