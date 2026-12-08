import type { DoctorContext, FindingInput } from "./rules.ts";

import { moduleContext, moduleLayout, SQL_MODULES } from "../../sql/index.ts";
import { isRecord } from "../guards.ts";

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
export function onUnknownRecordTypes(context: DoctorContext): FindingInput[] {
  const { config } = context;
  const registered = new Set(Object.keys(config.subjects));

  return Object.entries(config.blocks).flatMap(([instance, entry]) => {
    const own = ownTypes(context, instance, entry?.block ?? instance);

    return namedTypes(entry?.on)
      .filter((type) => !registered.has(type) && !own.has(type))
      .map((type): FindingInput => ({
        message: `blocks.${instance}.on names "${type}", which is not a record type. ${suggestion(type, registered)}`,
        target: `blocks.${instance}.on.${type}`,
      }));
  });
}

/**
 * The types the block accepts in `on` on its own, as its render reads them
 * (`ownTypes`): the share-links subjects of the installed blocks, say.
 */
function ownTypes(
  context: DoctorContext,
  instance: string,
  block: string,
): ReadonlySet<string> {
  const read = SQL_MODULES[block]?.ownTypes;

  if (read === undefined) {
    return new Set();
  }

  try {
    const { config } = context;

    return new Set(
      read(
        moduleContext(
          block,
          moduleLayout(config),
          config.blockNames,
          instance === block ? undefined : instance,
        ),
      ),
    );
  } catch {
    // A config the block can't render is reported by the rules that render.
    return new Set();
  }
}
