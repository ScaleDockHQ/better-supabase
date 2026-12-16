import { readFile } from "node:fs/promises";
import { join } from "node:path";

import type { ResolvedConfig } from "../../config/index.ts";
import type { SpecEntry } from "./entry.ts";

import {
  appTableEventSchema,
  defineEvents,
  event,
} from "../../blocks/index.ts";
import { defineMachineEvents } from "../../blocks/state-machine/index.ts";
import { eventCatalog } from "../../event-catalog/index.ts";
import { defineApi } from "../../spec/index.ts";
import { appTableEventTypes, recordedMachines } from "../../sql/index.ts";
import { blockConfigEntries } from "../gen/blocks.ts";
import { withTableTags } from "../gen/table-tags.ts";
import { isRecord } from "../guards.ts";
import { schemaTagComments } from "../schema-tags.ts";

/** The app's `name` and `version`, for the document's `info`. */
async function packageInfo(
  root: string,
): Promise<{ readonly name: string; readonly version: string }> {
  let parsed: unknown;

  try {
    parsed = JSON.parse(await readFile(join(root, "package.json"), "utf-8"));
  } catch {
    parsed = undefined;
  }

  const field = (key: string, fallback: string): string => {
    const value = isRecord(parsed) ? parsed[key] : undefined;

    return typeof value === "string" && value !== "" ? value : fallback;
  };

  return { name: field("name", "app"), version: field("version", "0.0.0") };
}

/**
 * The spec entry of an app that has none: the events the config's blocks, state
 * machines and app tables write to the outbox, from the event catalog (ADR
 * 1420). Only AsyncAPI describes events, so only it uses this.
 */
export async function configSpecEntry(
  config: ResolvedConfig,
): Promise<SpecEntry> {
  const { name, version } = await packageInfo(config.root);

  const machines = recordedMachines(
    {
      modules: config.blocks,
      instances: config.instances,
      subjects: config.subjects,
    },
    config.blockNames,
  );

  // `@bsb events` tags in the schema files count too, as they do for `gen`.
  const { appTables } = withTableTags(config, await schemaTagComments(config));

  const tables = Object.entries(appTables).flatMap(([table, spec]) =>
    appTableEventTypes(table, spec),
  );

  const catalog = eventCatalog(
    blockConfigEntries(config),
    defineMachineEvents(machines.names, machines.lifecycles),
    defineEvents(
      Object.fromEntries(
        tables.map((type) => [type, event(appTableEventSchema)]),
      ),
    ),
  );

  const api = defineApi(
    {
      meta: {
        version: 1,
        casing: "camel",
        tables: {},
        enums: {},
        functions: {},
      },
    },
    {
      info: {
        title: `${name} events`,
        version,
        description:
          "The events the installed blocks, the state machines and the app tables write to the outbox, as the relay sends them.",
      },
      events: { tables: false, cloudEvents: { source: `/${name}`, catalog } },
    },
  );

  return { api, documents: new Map(), formats: [] };
}
