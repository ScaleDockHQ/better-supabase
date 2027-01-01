import type { CommandSpec } from "./command-spec.ts";

/** `db policy` in the command manifest. */
export const DB_POLICY: CommandSpec = {
  name: "policy",
  description: "Shows and sets what a database records about how it may change",
  docs: "/docs/cli/db#policy",
  effects: [],
  subcommands: [
    {
      name: "show",
      description:
        "Prints how the database may change, and whether losing data or widening access is forbidden, needs consent or is permitted",
      docs: "/docs/cli/db#policy",
      examples: [
        {
          command: "better-supabase db policy show --json",
          description: "Prints the policy for a script",
        },
      ],
      effects: [{ kind: "database", access: "read" }],
    },
    {
      name: "set",
      description:
        "Records the policy in the database, where every better-supabase command that changes it reads it",
      docs: "/docs/cli/db#policy",
      examples: [
        {
          command:
            "better-supabase db policy set --change migrate --data-loss forbidden --access-widening consent",
          description:
            "Allows only migrations, none that destroys data, and asks before one that widens access",
        },
      ],
      effects: [{ kind: "database", access: "write" }],
    },
  ],
};

/** `db template` in the command manifest. */
export const DB_TEMPLATE: CommandSpec = {
  name: "template",
  description:
    "Saves, lists and drops the template databases db reset and db test copy",
  docs: "/docs/cli/db#template",
  effects: [{ kind: "database", access: "write" }],
  subcommands: [
    {
      name: "save",
      description:
        "Copies postgres as it is now into the template for the files on disk, after a supabase db push or a sync",
      docs: "/docs/cli/db#template",
      effects: [{ kind: "database", access: "write" }],
    },
    {
      name: "ls",
      description: "Lists the template databases in the local stack",
      docs: "/docs/cli/db#template",
      effects: [{ kind: "database", access: "read" }],
    },
    {
      name: "drop",
      description: "Drops every template database in the local stack",
      docs: "/docs/cli/db#template",
      effects: [{ kind: "database", access: "write" }],
    },
  ],
};
