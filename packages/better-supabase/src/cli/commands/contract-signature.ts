import { readFile, writeFile } from "node:fs/promises";
import { resolve } from "node:path";

import type { ResolvedConfig } from "../../config/index.ts";
import type { EntryDiff } from "../contract/diff.ts";
import type { ContractFile } from "../contract/read.ts";
import type { SignatureStatus, StampedFile } from "../contract/signature.ts";
import type { ContractStorage } from "../contract/storage.ts";
import type { AnyCommand } from "../core/command.ts";
import type { CommandResult } from "../core/io.ts";
import type { CliEnv } from "../env.ts";
import type { Snapshot } from "../introspect/types.ts";

import { databaseUrl, stdinDatabaseUrl } from "../config.ts";
import { getBlockOwners } from "../contract/block-owners.ts";
import { diffEntries, diffLines, isEmptyDiff } from "../contract/diff.ts";
import { contractFile, getContract } from "../contract/read.ts";
import {
  pendingAfter,
  getSignature,
  signatureStatus,
  stampedFiles,
  stampOf,
  withStamp,
} from "../contract/signature.ts";
import { storageOf } from "../contract/storage.ts";
import { databaseHost, isLocalDatabaseUrl } from "../core/agent.ts";
import { defineCliCommand } from "../core/command.ts";
import { CliError } from "../core/errors.ts";
import { commandMeta } from "../core/manifest.ts";
import { connect } from "../db.ts";
import { runProcess } from "../exec.ts";
import { contractScope } from "../gen/api-schemas.ts";
import { isRecord } from "../guards.ts";
import { schemaFiles } from "../introspect/lite.ts";
import { pgSource } from "../introspect/source.ts";
import { readSupabaseConfig } from "../supabase-config.ts";
import { getSnapshot, openSource } from "./snapshot.ts";
import { DB_URL_STDIN_ARG, SOURCE_ARGS } from "./source-args.ts";

const DATABASE_ARGS = {
  ...DB_URL_STDIN_ARG,
  "project-ref": SOURCE_ARGS["project-ref"],
} as const;

const INSTALL =
  "Add the database-signature block (`better-supabase add database-signature`) and run its migration first.";

const projectContract = (config: ResolvedConfig): Promise<ContractFile> =>
  getContract(resolve(config.root, contractFile(config)));

const migrationsOf = async (config: ResolvedConfig) =>
  (await schemaFiles(config.root, await readSupabaseConfig(config.root, {})))
    .migrations;

/** The live objects under the same blocks `gen` groups the contract by. */
const liveStorage = async (
  config: ResolvedConfig,
  snapshot: Snapshot,
): Promise<ContractStorage> =>
  storageOf(snapshot, {
    ...contractScope(config),
    owners: await getBlockOwners(config),
  });

/** What differs between the contract and a database, when both name objects. */
const differences = (
  contract: ContractFile,
  live: ContractStorage,
): EntryDiff | undefined =>
  contract.objects && diffEntries(contract.objects.objects, live.objects);

const differenceLines = (diff: EntryDiff | undefined): string[] =>
  diff === undefined || isEmptyDiff(diff)
    ? []
    : [
        "Objects in the database, compared with the contract:",
        ...diffLines(diff),
      ];

const HEADLINES: Readonly<Record<SignatureStatus, string>> = {
  match: "The database matches the contract.",
  mismatch: "The database is signed for another contract.",
  drift: "The schema changed after the database was signed.",
  unsigned: "The database has no signature.",
};

const pendingLines = (pending: readonly StampedFile[] | undefined): string[] =>
  pending === undefined || pending.length === 0
    ? []
    : [
        "Migrations after the signed one:",
        ...pending.map(({ path }) => `  ${path}`),
      ];

function nextStep(status: SignatureStatus, matches: boolean): string[] {
  switch (status) {
    case "match": {
      return [];
    }

    case "mismatch": {
      return [
        "Run the pending migrations, or deploy the app built for this database.",
      ];
    }

    case "drift": {
      return ["Write the change as a migration, or undo it in the database."];
    }

    case "unsigned": {
      return [
        matches
          ? "Its schema matches the contract. Run `better-supabase contract sign`."
          : "Its schema differs from the contract too. Run the migrations first.",
      ];
    }

    default: {
      return status satisfies never;
    }
  }
}

export const contractVerifyCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("contract verify"),
  args: DATABASE_ARGS,
  run: async (args, { config, env, io, signal }): Promise<CommandResult> => {
    const dbUrl = await stdinDatabaseUrl(args["db-url-stdin"], io);
    const contract = await projectContract(config);

    const source = {
      live: true,
      ...(dbUrl === undefined ? {} : { dbUrl }),
      ...(args["project-ref"] === undefined
        ? {}
        : { projectRef: args["project-ref"] }),
      ...(signal ? { signal } : {}),
    };

    const db = await openSource(config, env, source);

    try {
      const signature = await getSignature(db.queryable);

      const snapshot = await getSnapshot(config, env, source, connect, () =>
        Promise.resolve(db),
      );

      const live = await liveStorage(config, snapshot);
      const { storage } = contract.contract;

      const status = signatureStatus({
        contract: storage,
        live: live.hash,
        signed: signature?.storage,
      });

      const diff = differences(contract, live);

      const pending =
        status === "mismatch" && signature
          ? pendingAfter(
              stampedFiles(await migrationsOf(config)),
              signature.storage,
            )
          : undefined;

      return {
        // A report, so `--json` puts it on stdout for the script that asked.
        ...(status === "match"
          ? { code: 0 }
          : { code: 1, errorCode: "findings" as const }),
        output: [
          HEADLINES[status],
          `  contract  ${storage}`,
          `  database  ${live.hash}`,
          `  signed    ${signature === undefined ? "never" : `${signature.storage} at ${signature.signedAt}`}`,
          ...pendingLines(pending),
          ...differenceLines(diff),
          ...nextStep(status, live.hash === storage),
        ].join("\n"),
        data: {
          status,
          contract: storage,
          database: live.hash,
          ...(signature === undefined ? {} : { signature }),
          ...(diff === undefined ? {} : { objects: diff }),
          ...(pending === undefined
            ? {}
            : { pending: pending.map(({ path }) => path) }),
        },
      };
    } finally {
      await db.close();
    }
  },
});

export const contractSignCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("contract sign"),
  args: DB_URL_STDIN_ARG,
  run: async (
    args,
    { config, env, io, requireConsent },
  ): Promise<CommandResult> => {
    const contract = await projectContract(config);

    const url = await databaseUrl(
      config,
      env,
      await stdinDatabaseUrl(args["db-url-stdin"], io),
    );

    if (!isLocalDatabaseUrl(url)) {
      requireConsent({
        effect: "database-write",
        detail: `contract sign records ${contract.contract.storage} on ${databaseHost(url)}`,
      });
    }

    const db = await pgSource(url);

    try {
      const present = await db.queryable.query(
        "select to_regprocedure('better_supabase.sign_database(text, text)')::text as name",
      );

      const found: unknown = present.rows[0];

      if (!isRecord(found) || typeof found["name"] !== "string") {
        throw new CliError(
          "not_found",
          `The database can't hold a signature yet. ${INSTALL}`,
        );
      }

      const live = await liveStorage(
        config,
        await getSnapshot(config, env, { live: true }, connect, () =>
          Promise.resolve(db),
        ),
      );

      const { storage } = contract.contract;

      // A signature is a claim about the schema, so it is never written on trust.
      if (live.hash !== storage) {
        return {
          code: 1,
          errorCode: "failed",
          error: [
            "The schema of the database differs from the contract, so it was not signed.",
            ...differenceLines(differences(contract, live)),
          ].join("\n"),
        };
      }

      await db.queryable.query(
        `select better_supabase.sign_database('${storage}')`,
      );

      return {
        code: 0,
        output: `Signed ${databaseHost(url)}: ${storage}`,
        data: { storage },
      };
    } finally {
      await db.close();
    }
  },
});

/** Whether the default branch already has `path`, so a database may have run it. */
async function isPublished(
  config: ResolvedConfig,
  path: string,
  env: CliEnv,
): Promise<boolean> {
  const { code } = await runProcess(
    "git",
    ["cat-file", "-e", `origin/HEAD:./${path}`],
    config.root,
    env,
  ).catch(() => ({ code: 1 }));

  return code === 0;
}

export const contractStampCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("contract stamp"),
  args: {
    check: {
      type: "boolean",
      description:
        "Write nothing; exit 1 when the newest migration needs a stamp",
    },
  },
  run: async (args, { config, env }): Promise<CommandResult> => {
    const migrations = await migrationsOf(config);
    const newest = migrations.at(-1);

    if (newest === undefined) {
      throw new CliError("not_found", "supabase/migrations is empty.");
    }

    const { contract } = await projectContract(config);

    const snapshot = await getSnapshot(config, env, { sql: true, cache: true });
    const replayed = await liveStorage(config, snapshot);

    if (replayed.hash !== contract.storage) {
      throw new CliError(
        "failed",
        "The contract does not match the migrations. Run `better-supabase contract emit` first.",
      );
    }

    if (
      !snapshot.extras.tables.some(
        (table) =>
          table.schema === "better_supabase" &&
          table.name === "database_signatures",
      )
    ) {
      throw new CliError("not_found", INSTALL);
    }

    const to = contract.storage;
    const data = { file: newest.path, to };

    if (stampOf(newest.sql)?.to === to) {
      return { code: 0, output: `${newest.path} is stamped with ${to}`, data };
    }

    if (args.check === true) {
      return {
        code: 1,
        errorCode: "failed",
        error: `${newest.path} is not stamped with the contract. Run \`better-supabase contract stamp\`.`,
      };
    }

    if (await isPublished(config, newest.path, env)) {
      throw new CliError(
        "failed",
        `${newest.path} is on the default branch, so a database may have run it. Create a migration (\`supabase migration new sign_database\`) and stamp that one.`,
      );
    }

    const from = stampedFiles(migrations.slice(0, -1)).findLast(
      ({ stamp }) => stamp !== undefined,
    )?.stamp?.to;

    await writeFile(
      resolve(config.root, newest.path),
      withStamp(await readFile(resolve(config.root, newest.path), "utf-8"), {
        ...(from === undefined ? {} : { from }),
        to,
      }),
    );

    return {
      code: 0,
      output: `Stamped ${newest.path}\n  from  ${from ?? "no earlier stamp"}\n  to    ${to}`,
      data: { ...data, ...(from === undefined ? {} : { from }) },
    };
  },
});

export const contractPendingCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("contract pending"),
  args: {
    signature: {
      type: "positional",
      required: true,
      description: "The hash the database is signed with",
      valueHint: "sha256:...",
    },
  },
  run: async (args, { config }): Promise<CommandResult> => {
    const files = stampedFiles(await migrationsOf(config));
    const pending = pendingAfter(files, args.signature);

    if (pending === undefined) {
      throw new CliError(
        "not_found",
        `No migration ends at ${args.signature}. The database was signed from another branch, or by hand.`,
      );
    }

    return {
      code: 0,
      output:
        pending.length === 0
          ? "Nothing to run: the newest migration ends at this signature."
          : [
              `${String(pending.length)} migrations run on this database:`,
              ...pending.map(({ path }) => `  ${path}`),
            ].join("\n"),
      data: { signature: args.signature, pending },
    };
  },
});
