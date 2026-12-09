import type { DoctorContext, FindingInput } from "./rules.ts";

import { moduleContext, SQL_MODULES } from "../../sql/index.ts";
import { isRecord } from "../guards.ts";
import { generatorLayout } from "./module-files.ts";

/**
 * The record types `on` names: list entries or object keys. A key whose entry
 * carries its own `table` registers the type inline, so it isn't counted.
 */
function namedTypes(on: unknown): readonly string[] {
  if (Array.isArray(on)) {
    return on.filter((type): type is string => typeof type === "string");
  }

  return isRecord(on)
    ? Object.entries(on)
        .filter(([, entry]) => !(isRecord(entry) && "table" in entry))
        .map(([type]) => type)
    : [];
}

const unified = (name: string): string => name.replaceAll("-", "_");

function suggestion(type: string, registered: ReadonlySet<string>): string {
  const close = [...registered].find((name) => unified(name) === unified(type));

  return close === undefined
    ? "Register it in recordTypes, or remove it from on."
    : `Did you mean "${close}"? Write that name in on, or register "${type}" in recordTypes.`;
}

/**
 * Block entries whose `on` names a type `recordTypes` doesn't register. The
 * block's SQL refuses such a type when it renders, so this reports it before
 * `gen`.
 */
export async function onUnknownRecordTypes(
  context: DoctorContext,
): Promise<FindingInput[]> {
  const { config } = context;
  const registered = new Set(Object.keys(config.subjects));

  const findings = await Promise.all(
    Object.entries(config.blocks).map(async ([instance, entry]) => {
      const named = namedTypes(entry?.on).filter(
        (type) => !registered.has(type),
      );

      if (named.length === 0) {
        return [];
      }

      const own = await ownTypes(context, instance, entry?.block ?? instance);

      if (own instanceof Error) {
        return [
          {
            message: `blocks.${instance}.on names ${named.map((type) => `"${type}"`).join(", ")}, which recordTypes doesn't register, and doctor could not render the block to read the types it accepts on its own: ${own.message}`,
            target: `blocks.${instance}.on`,
          },
        ];
      }

      return named
        .filter((type) => !own.has(type))
        .map((type): FindingInput => ({
          message: `blocks.${instance}.on names "${type}", which is not a record type. ${suggestion(type, registered)}`,
          target: `blocks.${instance}.on.${type}`,
        }));
    }),
  );

  return findings.flat();
}

/**
 * The types the block accepts in `on` on its own, as its render reads them
 * (`ownTypes`): the share-links subjects of the installed blocks, say. The
 * render reads the layout `gen` renders with, mapping tags and the app's own
 * tables included. A render that fails comes back as its error, so the rule
 * reports it.
 */
async function ownTypes(
  context: DoctorContext,
  instance: string,
  block: string,
): Promise<ReadonlySet<string> | Error> {
  const read = SQL_MODULES[block]?.ownTypes;

  if (read === undefined) {
    return new Set();
  }

  try {
    return new Set(
      read(
        moduleContext(
          block,
          await generatorLayout(context),
          context.config.blockNames,
          instance === block ? undefined : instance,
        ),
      ),
    );
  } catch (error) {
    return error instanceof Error ? error : new Error(String(error));
  }
}
