/**
 * Renders the JSON Schema of each command's `data` from `src/cli/results` to
 * `schemas/cli-data/`, drops the files of commands that are gone, then formats
 * them with Oxfmt.
 */
import { execFileSync } from "node:child_process";
import { mkdir, rm, writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";

import { dataSchemas, SCHEMAS_DIR } from "../tests/cli/data-schemas.ts";

const folder = new URL("cli-data/", SCHEMAS_DIR);
const files = dataSchemas();

await rm(folder, { recursive: true, force: true });

await mkdir(folder, { recursive: true });

for (const [file, schema] of files) {
  await writeFile(
    new URL(file, SCHEMAS_DIR),
    `${JSON.stringify(schema, null, 2)}\n`,
  );
}

execFileSync("pnpm", ["exec", "oxfmt", fileURLToPath(folder)], {
  stdio: "inherit",
});

console.log(`wrote ${String(files.size)} files to schemas/cli-data`);
