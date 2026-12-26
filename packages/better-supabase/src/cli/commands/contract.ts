import { resolve } from "node:path";

import type { AnyCommand } from "../core/command.ts";
import type { CommandResult } from "../core/io.ts";

import { diffContracts, diffLines, isEmptyDiff } from "../contract/diff.ts";
import { contractFile, getContract } from "../contract/read.ts";
import { defineCliCommand } from "../core/command.ts";
import { PLAN_ARGS } from "../core/files.ts";
import { display } from "../core/io.ts";
import { commandMeta } from "../core/manifest.ts";
import { runTasks } from "./gen-tasks.ts";
import { SOURCE_ARGS, sourceArgs, sourceFlags } from "./source-args.ts";

export const contractEmitCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("contract emit"),
  args: { ...PLAN_ARGS, ...SOURCE_ARGS },
  run: async (args, context) => {
    const source = await sourceArgs(args, context.io);

    return context.log.progress("Writing the contract", () =>
      runTasks(["types"], {
        config: context.config,
        ...(context.configFile ? { configFile: context.configFile } : {}),
        env: context.env,
        check: args.check === true,
        dryRun: args["dry-run"] === true,
        force: args.force === true,
        paint: context.paint,
        clientOnly: true,
        ...source,
        ...(sourceFlags(args).length === 0 ? { sql: true } : {}),
        ...(context.signal ? { signal: context.signal } : {}),
        cache: true,
      }),
    );
  },
});

const FILE_ARG = {
  type: "positional",
  required: false,
  description: "The contract to read; defaults to the project's own",
  valueHint: "contract.json",
} as const;

export const contractShowCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("contract show"),
  args: { file: FILE_ARG },
  run: async (args, { config, cwd }): Promise<CommandResult> => {
    const path =
      args.file === undefined
        ? resolve(config.root, contractFile(config))
        : resolve(cwd, args.file);

    const { contract, objects } = await getContract(path);

    const count = (value: object): number => Object.keys(value).length;

    const counts = {
      tables: count(contract.schema.tables),
      functions: count(contract.schema.functions),
      enums: count(contract.schema.enums),
      ...(objects === undefined ? {} : { objects: count(objects.objects) }),
    };

    return {
      code: 0,
      output: [
        display(config.root, path),
        `  hash     ${contract.hash}`,
        `  storage  ${contract.storage}`,
        `  ${Object.entries(counts)
          .map(([name, total]) => `${String(total)} ${name}`)
          .join(", ")}`,
      ].join("\n"),
      data: {
        file: display(config.root, path),
        hash: contract.hash,
        storage: contract.storage,
        ...counts,
      },
    };
  },
});

export const contractDiffCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("contract diff"),
  args: {
    from: {
      type: "positional",
      required: true,
      description: "The contract to compare from",
      valueHint: "contract.json",
    },
    to: {
      ...FILE_ARG,
      description: "The contract to compare to; defaults to the project's own",
    },
    check: { type: "boolean", description: "Exit 1 when the contracts differ" },
  },
  run: async (args, { config, cwd }): Promise<CommandResult> => {
    const from = await getContract(resolve(cwd, args.from));

    const to = await getContract(
      args.to === undefined
        ? resolve(config.root, contractFile(config))
        : resolve(cwd, args.to),
    );

    const diff = diffContracts(from, to);

    // A report, so `--json` puts it on stdout for the script that asked.
    const exit =
      args.check === true && !diff.equal
        ? { code: 1, errorCode: "findings" as const }
        : { code: 0 };

    const data = {
      ...diff,
      from: { hash: from.contract.hash, storage: from.contract.storage },
      to: { hash: to.contract.hash, storage: to.contract.storage },
    };

    if (diff.equal) {
      return { ...exit, output: `Same contract: ${from.contract.hash}`, data };
    }

    const storage =
      from.contract.storage === to.contract.storage
        ? ["Database: unchanged"]
        : diff.objects === undefined
          ? [
              "Database: changed. The object hashes (contract.objects.json) are not beside both contracts, so the objects can't be named.",
            ]
          : ["Database:", ...diffLines(diff.objects)];

    return {
      ...exit,
      output: [
        ...storage,
        ...(isEmptyDiff(diff.schema)
          ? ["Client: unchanged"]
          : ["Client:", ...diffLines(diff.schema)]),
      ].join("\n"),
      data,
    };
  },
});
