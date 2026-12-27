import type { ValidateFunction } from "ajv";

import addFormats from "ajv-formats";
import Ajv2020 from "ajv/dist/2020.js";
import { readdirSync, readFileSync } from "node:fs";
import { expect } from "vitest";

import type { CommandResult } from "../../src/cli/core/io.ts";

import {
  COMMANDS_WITHOUT_DATA,
  dataSchemaFile,
  SCHEMAS_URL,
} from "../../src/cli/core/data-schemas.ts";
import { findSpec } from "../../src/cli/core/manifest.ts";
import { problems } from "./standards/validator.ts";

const SCHEMAS = new URL("../../schemas/", import.meta.url);

const engine = new Ajv2020({ strict: false, allErrors: true });

addFormats(engine);

for (const folder of ["", "cli-data/"]) {
  for (const file of readdirSync(new URL(folder, SCHEMAS))) {
    // error-codes.json is the raise-code catalog, not a JSON Schema.
    if (file.endsWith(".json") && file !== "error-codes.json") {
      engine.addSchema(
        JSON.parse(
          readFileSync(new URL(`${folder}${file}`, SCHEMAS), "utf-8"),
        ) as object,
      );
    }
  }
}

/** The compiled schema of a command's `data`, or `undefined` without one. */
export const dataValidator = (command: string): ValidateFunction | undefined =>
  engine.getSchema(`${SCHEMAS_URL}${dataSchemaFile(command)}`);

/**
 * What keeps `data` from matching the published schema of `command`. A command
 * a test registers itself is not in the manifest and has no schema to match.
 */
export function dataProblems(command: string, data: unknown): string[] {
  if (findSpec(command.split(" ")) === undefined) {
    return [];
  }

  if (COMMANDS_WITHOUT_DATA.includes(command)) {
    return [`${command} printed data, and the manifest says it prints none`];
  }

  const validate = dataValidator(command);

  if (validate === undefined) {
    return [`${command} has no data schema: add one to src/cli/results`];
  }

  const found = problems(validate, data);

  return found.length === 0
    ? []
    : [
        `${command} printed data that ${dataSchemaFile(command)} does not describe: ${found.join("; ")} in ${JSON.stringify(data)}`,
      ];
}

/**
 * `run`, with the `data` it returns held against the schema of `command`. For
 * tests that call a command's function rather than the CLI, which
 * `tests/setup/cli-data.ts` does not see.
 */
export const checkingData =
  <Args extends readonly unknown[]>(
    command: string,
    run: (...args: Args) => Promise<CommandResult>,
  ) =>
  async (...args: Args): Promise<CommandResult> => {
    const result = await run(...args);

    if (result.data !== undefined) {
      expect(
        dataProblems(command, JSON.parse(JSON.stringify(result.data))),
      ).toEqual([]);
    }

    return result;
  };
