import { readdirSync, readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

import { builtinCommands } from "../../src/cli/builtin-commands.ts";
import { defineCliCommand } from "../../src/cli/core/command.ts";
import {
  COMMANDS_WITHOUT_DATA,
  dataSchemaFile,
  dataSchemaUrl,
} from "../../src/cli/core/data-schemas.ts";
import { createCli, run } from "../../src/cli/core/run.ts";
import { COMMAND_DATA, publishedFile } from "../../src/cli/results/index.ts";
import { dataSchemas, SCHEMAS_DIR } from "./data-schemas.ts";
import { dataProblems, dataValidator } from "./data-validator.ts";
import { metaSchema2020, problems } from "./standards/validator.ts";

interface Listed {
  readonly path: string;
  readonly data?: string;
  readonly commands?: readonly Listed[];
}

const flat = (commands: readonly Listed[]): Listed[] =>
  commands.flatMap((command) => [command, ...flat(command.commands ?? [])]);

const runnable = [...builtinCommands().loaders.keys()];

const withData = runnable.filter(
  (path) => !COMMANDS_WITHOUT_DATA.includes(path),
);

const readSchema = (file: string): unknown =>
  JSON.parse(readFileSync(new URL(file, SCHEMAS_DIR), "utf-8"));

describe("schemas/cli-data", () => {
  it("has a schema for every command that prints data, and no other", () => {
    expect(Object.keys(COMMAND_DATA).toSorted()).toEqual(withData.toSorted());
    expect(
      COMMANDS_WITHOUT_DATA.filter((path) => !runnable.includes(path)),
    ).toEqual([]);
  });

  it("holds the rendered schemas and nothing else", () => {
    // Compared as JSON: Oxfmt formats the files after the script writes them.
    const files = dataSchemas();

    expect(
      readdirSync(new URL("cli-data/", SCHEMAS_DIR))
        .map((file) => `cli-data/${file}`)
        .toSorted(),
    ).toEqual([...files.keys()].toSorted());

    for (const [file, schema] of files) {
      expect(readSchema(file)).toEqual(JSON.parse(JSON.stringify(schema)));
    }
  });

  it("links a command to the document schema that describes its data", () => {
    const documents = Object.entries(COMMAND_DATA).flatMap(
      ([command, schema]) => {
        const file = publishedFile(schema);

        return file === undefined ? [] : [[command, file]];
      },
    );

    expect(documents).toEqual(
      withData
        .filter((path) => !dataSchemaFile(path).startsWith("cli-data/"))
        .map((path) => [path, dataSchemaFile(path)]),
    );
  });

  it("holds valid JSON Schemas whose references resolve", () => {
    for (const command of withData) {
      expect(
        problems(metaSchema2020(), readSchema(dataSchemaFile(command))),
      ).toEqual([]);

      expect(dataValidator(command)).toBeTypeOf("function");
    }
  });
});

describe("--help --json", () => {
  it("lists the data schema of each command", async () => {
    const { stdout } = await run(["--help", "--json"]);
    const { commands } = JSON.parse(stdout) as { commands: Listed[] };

    const listed = flat(commands).flatMap(({ path, data }) =>
      data === undefined ? [] : [[path, data]],
    );

    expect(Object.fromEntries(listed)).toEqual(
      Object.fromEntries(withData.map((path) => [path, dataSchemaUrl(path)])),
    );
  });

  it("lists no data schema for a command the app registers", async () => {
    const hello = defineCliCommand({
      meta: { name: "hello", description: "Say hello" },
      args: {},
      run: () => Promise.resolve({ code: 0, data: { hello: true } }),
    });

    const { stdout } = await createCli({ commands: { hello } }).run([
      "hello",
      "--help",
      "--json",
    ]);

    const { commands } = JSON.parse(stdout) as { commands: Listed[] };

    expect(commands).toMatchObject([{ path: "hello" }]);
    expect(commands[0]).not.toHaveProperty("data");
  });
});

describe("dataProblems", () => {
  it("names the field that departs from the command's schema", () => {
    expect(dataProblems("logout", { loggedIn: false })).toEqual([]);

    expect(dataProblems("logout", { loggedIn: false, extra: 1 })).toEqual([
      expect.stringContaining("extra"),
    ]);
  });

  it("refuses data from a command that prints none", () => {
    expect(dataProblems("mcp", {})).toEqual([
      expect.stringContaining("prints none"),
    ]);
  });

  it("skips commands outside the manifest", () => {
    expect(dataProblems("hello", { anything: true })).toEqual([]);
  });
});
