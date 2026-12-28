import type { CommandSpec } from "./command-spec.ts";

import { FILES, MANAGEMENT_API, READS_DATABASE } from "./command-spec.ts";

export const CONTRACT_COMMAND: CommandSpec = {
  name: "contract",
  description:
    "Works with contract.json, the hashed description of the database that the client is built from",
  group: "generate",
  docs: "/docs/cli/contract",
  effects: [FILES],
  subcommands: [
    {
      name: "emit",
      description:
        "Writes contract.json and the typed client from the project's SQL files, without a database",
      docs: "/docs/cli/contract#contract-emit",
      examples: [
        {
          command: "better-supabase contract emit",
          description:
            "Replays supabase/migrations in memory and writes the contract",
        },
        {
          command: "better-supabase contract emit --check",
          description:
            "Exits 1 when the contract does not match the SQL files, for CI",
        },
      ],
      effects: [
        FILES,
        { ...READS_DATABASE, when: "--db-url-stdin" },
        MANAGEMENT_API,
      ],
    },
    {
      name: "show",
      description: "Prints a contract's hashes and what it holds",
      docs: "/docs/cli/contract#contract-show",
      effects: [],
    },
    {
      name: "diff",
      description:
        "Names the database objects and client entries that differ between two contracts",
      docs: "/docs/cli/contract#contract-diff",
      examples: [
        {
          command: "better-supabase contract diff ../main/contract.json",
          description: "Compares another checkout's contract with this one",
        },
      ],
      effects: [],
    },
    {
      name: "stamp",
      description:
        "Ends the newest migration with the contract's hash, so a database that runs it is signed",
      docs: "/docs/cli/contract#contract-stamp",
      examples: [
        {
          command: "better-supabase contract stamp --check",
          description:
            "Exits 1 when the newest migration has no current stamp, for CI",
        },
      ],
      effects: [FILES],
    },
    {
      name: "sign",
      description:
        "Records the contract's hash in a database whose schema already matches it",
      docs: "/docs/cli/contract#contract-sign",
      effects: [{ kind: "database", access: "write" }],
    },
    {
      name: "verify",
      description:
        "Compares the database, its signature and the contract; exits 1 on a mismatch, drift or no signature",
      docs: "/docs/cli/contract#contract-verify",
      examples: [
        {
          command: "better-supabase contract verify --project-ref abcdefgh",
          description: "Checks a hosted project before a deploy",
        },
      ],
      effects: [READS_DATABASE, MANAGEMENT_API],
    },
    {
      name: "pending",
      description:
        "Lists the migrations that run on a database with this signature, without connecting",
      docs: "/docs/cli/contract#contract-pending",
      examples: [
        {
          command: "better-supabase contract pending sha256:4f0c...",
          description: "Shows what a deploy to that database runs",
        },
      ],
      effects: [],
    },
  ],
};
