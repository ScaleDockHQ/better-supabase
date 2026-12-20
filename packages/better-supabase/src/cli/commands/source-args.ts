import type { CliValues, CliOptions } from "../core/command.ts";
import type { CliIo } from "../core/io.ts";
import type { SnapshotSource } from "./snapshot.ts";

import { stdinDatabaseUrl } from "../config.ts";
import { CliError } from "../core/errors.ts";
import { DB_URL_STDIN_ARG, SOURCE_ARGS, STACK_ARG } from "./shared-args.ts";

export { DB_URL_STDIN_ARG, SOURCE_ARGS, STACK_ARG };

/** The source flags `args` sets, as typed on the command line. */
export function sourceFlags(args: CliOptions<typeof SOURCE_ARGS>): string[] {
  return [
    ...(args.snapshot === undefined ? [] : ["--snapshot"]),
    ...(args["db-url-stdin"] === true ? ["--db-url-stdin"] : []),
    ...(args["project-ref"] === undefined ? [] : ["--project-ref"]),
  ];
}

export async function sourceArgs(
  args: CliValues<typeof SOURCE_ARGS>,
  io: CliIo,
): Promise<SnapshotSource> {
  const snapshotPath = args.snapshot;

  const live = (["db-url-stdin", "project-ref"] as const).find(
    (flag) => args[flag] !== undefined && args[flag] !== false,
  );

  if (snapshotPath && live) {
    throw new CliError(
      "usage",
      `--snapshot reads a saved file and --${live} reads a database. Pass one of them.`,
      { flag: "--snapshot" },
    );
  }

  const dbUrl = await stdinDatabaseUrl(args["db-url-stdin"], io);
  const projectRef = args["project-ref"];

  return {
    ...(snapshotPath ? { snapshotPath } : {}),
    ...(dbUrl ? { dbUrl } : {}),
    ...(projectRef ? { projectRef } : {}),
  };
}
