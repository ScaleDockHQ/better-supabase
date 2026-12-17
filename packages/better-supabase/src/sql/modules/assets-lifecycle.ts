import type { BlockSqlContext } from "../context.ts";
import type { StateMachineContribution } from "../contributions.ts";

import { isRecord } from "../../core/guards.ts";
import { assetStatuses } from "./assets-shape.ts";
import { transitionTrigger } from "./state-machine.ts";

const WHERE = "blocks.assets.options.lifecycle";

/** `options.lifecycle`, checked: the first status and the allowed moves. */
export interface AssetLifecycle {
  readonly initial: string;
  readonly transitions: Readonly<Record<string, readonly string[]>>;
}

const isStrings = (value: unknown): value is readonly string[] =>
  Array.isArray(value) && value.every((item) => typeof item === "string");

/**
 * The block's own moves, which every lifecycle keeps: an asset goes into and
 * out of maintenance, and any asset can be retired.
 */
function withBuiltIns(
  statuses: readonly string[],
  given: Readonly<Record<string, readonly string[]>>,
): Readonly<Record<string, readonly string[]>> {
  const builtIn = (from: string): readonly string[] => {
    switch (from) {
      case "active": {
        return ["maintenance", "retired"];
      }

      case "maintenance": {
        return ["active", "retired"];
      }

      case "retired": {
        return [];
      }

      default: {
        return ["retired"];
      }
    }
  };

  return Object.fromEntries(
    statuses.map((from) => [
      from,
      [...new Set([...(given[from] ?? []), ...builtIn(from)])].filter(
        (to) => to !== from,
      ),
    ]),
  );
}

/**
 * `blocks.assets.options.lifecycle`, or undefined without it. Every status it
 * names is one the assets table accepts, so add the trading or review statuses
 * through `options.statuses` first.
 */
export function assetLifecycle(
  ctx: BlockSqlContext,
): AssetLifecycle | undefined {
  const raw = ctx.option("lifecycle");

  if (raw === undefined) {
    return undefined;
  }

  if (!isRecord(raw) || !isRecord(raw["transitions"])) {
    throw new TypeError(`${WHERE} is an object with transitions`);
  }

  if (ctx.mode === "custom") {
    throw new TypeError(
      `${WHERE} needs the block's own assets table; over your own table, add a machine to blocks.state-machine.options.machines`,
    );
  }

  const statuses = assetStatuses(ctx);
  const initial = raw["initial"] ?? "active";

  if (typeof initial !== "string" || !statuses.includes(initial)) {
    throw new TypeError(
      `${WHERE}.initial must be one of the asset statuses: ${statuses.join(", ")}`,
    );
  }

  const given: Record<string, readonly string[]> = {};

  for (const [from, to] of Object.entries(raw["transitions"])) {
    if (!statuses.includes(from)) {
      throw new TypeError(
        `${WHERE}.transitions.${from} is not an asset status; add it to blocks.assets.options.statuses`,
      );
    }

    if (!isStrings(to) || to.some((status) => !statuses.includes(status))) {
      throw new TypeError(
        `${WHERE}.transitions.${from} lists statuses the assets table accepts: ${statuses.join(", ")}`,
      );
    }

    given[from] = to;
  }

  return { initial, transitions: withBuiltIns(statuses, given) };
}

/** The machine's name: the asset entity's subject type. */
const machineName = (ctx: BlockSqlContext): string =>
  ctx.naming.rename("asset");

/** The `asset` machine for the state-machine block, with `options.lifecycle`. */
export function assetLifecycleMachine(
  own: BlockSqlContext,
): readonly StateMachineContribution[] {
  const lifecycle = assetLifecycle(own);

  if (lifecycle === undefined) {
    return [];
  }

  const { schema, name } = own.tableName("assets");

  return [
    {
      name: machineName(own),
      entry: {
        table: `${schema}.${name}`,
        column: own.colName("assets", "status"),
        id: own.colName("assets", "id"),
        idType: "uuid",
        tenant: own.colName("assets", "tenant"),
        initial: lifecycle.initial,
        transitions: lifecycle.transitions,
      },
    },
  ];
}

/**
 * Attaches the state machine's transition trigger to the assets table, which
 * the state-machine block can't do because it installs first.
 */
export function assetLifecycleTrigger(ctx: BlockSqlContext): string {
  if (assetLifecycle(ctx) === undefined) {
    return "";
  }

  const { schema, name } = ctx.tableName("assets");

  return `
-- Status changes follow options.lifecycle through the state-machine block.
${transitionTrigger({
  name: machineName(ctx),
  table: `${schema}.${name}`,
  column: ctx.colName("assets", "status"),
  insertCheck: true,
})}`;
}
