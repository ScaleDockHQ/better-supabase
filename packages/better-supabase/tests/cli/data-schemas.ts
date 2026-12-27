/**
 * Renders `schemas/cli-data/*.json` from the valibot schemas in
 * `src/cli/results`. `scripts/gen-cli-data-schemas.ts` writes them,
 * `data-schemas.test.ts` fails when one is stale, and `tests/setup/cli-data.ts`
 * checks the results the tests print against them.
 */
import type * as v from "valibot";

import { toJsonSchema } from "@valibot/to-json-schema";

import {
  dataSchemaFile,
  SCHEMAS_URL,
} from "../../src/cli/core/data-schemas.ts";
import {
  COMMAND_DATA,
  NAMED,
  publishedFile,
} from "../../src/cli/results/index.ts";
import { tidy } from "../config/config-json-schema.ts";

export const SCHEMAS_DIR: URL = new URL("../../schemas/", import.meta.url);

type Json = Record<string, unknown>;

function isJson(value: unknown): value is Json {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

/** Every `$ref` in `node`. */
function refs(node: unknown): string[] {
  if (Array.isArray(node)) {
    return node.flatMap(refs);
  }

  if (!isJson(node)) {
    return [];
  }

  return Object.entries(node).flatMap(([key, value]) =>
    key === "$ref" && typeof value === "string" ? [value] : refs(value),
  );
}

/** The `$defs` that `body` reaches, through other definitions too. */
function definitionsOf(body: Json, $defs: Json): Json {
  const used = new Set<string>();
  const pending = refs(body);

  for (const ref of pending) {
    const name = ref.replace("#/$defs/", "");

    if (name in $defs && !used.has(name)) {
      used.add(name);
      pending.push(...refs($defs[name]));
    }
  }

  return Object.fromEntries(
    Object.entries($defs).filter(([name]) => used.has(name)),
  );
}

/** The JSON Schema of the `data` that `command` prints under `--json`. */
function dataSchema(command: string, schema: v.GenericSchema): Json {
  const rendered: unknown = tidy(
    toJsonSchema(schema, {
      target: "draft-2020-12",
      definitions: NAMED,
      overrideSchema: ({ valibotSchema }) => {
        const file = publishedFile(valibotSchema);

        return file === undefined
          ? undefined
          : { $ref: `${SCHEMAS_URL}${file}` };
      },
    }),
  );

  if (!isJson(rendered)) {
    throw new TypeError("toJsonSchema returned no object");
  }

  const { $schema: _dialect, $defs, ...body } = rendered;
  const named = definitionsOf(body, isJson($defs) ? $defs : {});

  return {
    $schema: "https://json-schema.org/draft/2020-12/schema",
    $id: `${SCHEMAS_URL}${dataSchemaFile(command)}`,
    title: `better-supabase ${command} data`,
    description: `The \`data\` of \`better-supabase ${command} --json\`, in the result and in an error document.`,
    ...body,
    ...(Object.keys(named).length === 0 ? {} : { $defs: named }),
  };
}

/**
 * The generated files by path under `schemas/`. A command whose data is a
 * schema published by hand has no file here: the listing links to that schema.
 */
export function dataSchemas(): ReadonlyMap<string, Json> {
  return new Map(
    Object.entries(COMMAND_DATA).flatMap(([command, schema]) =>
      publishedFile(schema) === undefined
        ? [[dataSchemaFile(command), dataSchema(command, schema)] as const]
        : [],
    ),
  );
}
