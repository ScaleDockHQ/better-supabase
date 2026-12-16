import type { StateMachineEvents } from "../../blocks/state-machine/events.ts";
import type { BlockSqlContext, BlockSqlEvents } from "../context.ts";
import type { BlockSqlUpgrade } from "../module-types.ts";

import { sqlString } from "../../core/template.ts";
import { machines } from "./state-machine-options.ts";

const SUBJECT = ["organizationId", "subjectType", "subjectId", "id"] as const;

/** Recorded for the machine's own entity: `deal.status_changed`. */
export const EVENTS: BlockSqlEvents<StateMachineEvents<"*", "*">> = {
  "*.status_changed": {
    subject: "statuses",
    payload: [...SUBJECT, "from", "to", "reason"],
  },
  "*.status_paused": {
    subject: "statuses",
    payload: [...SUBJECT, "until", "reason"],
  },
  "*.status_resumed": { subject: "statuses", payload: [...SUBJECT] },
  "*.status_flagged": {
    subject: "statuses",
    payload: [...SUBJECT, "flag", "enabled"],
  },
};

/** Each event the block recorded before version 5, and its verb now. */
const RENAMED: readonly (readonly [string, string])[] = [
  ["status.changed", "status_changed"],
  ["status.paused", "status_paused"],
  ["status.resumed", "status_resumed"],
  ["status.flagged", "status_flagged"],
];

const managed = (ctx: BlockSqlContext, module: string): boolean =>
  ctx.installed(module) && ctx.of(module).mode !== "custom";

/** A stored automation names one event and the record type it runs for. */
function rulesSql(ctx: BlockSqlContext, names: readonly string[]): string {
  if (!managed(ctx, "automations")) {
    return "";
  }

  const rules = ctx.of("automations");
  const trigger = rules.col("rules", "trigger");
  const type = rules.col("rules", "subjectType");

  return RENAMED.map(
    ([from, verb]) => `update ${rules.table("rules")} r
set ${trigger} = r.${type} || ${sqlString(`.${verb}`)}
where r.${trigger} = ${sqlString(from)} and r.${type} = any (${sqlString(`{${names.join(",")}}`)}::text[]);`,
  ).join("\n");
}

/** A webhook endpoint subscribed to every machine, so it gets each one's event. */
function endpointsSql(ctx: BlockSqlContext, names: readonly string[]): string {
  if (!managed(ctx, "webhooks")) {
    return "";
  }

  const webhooks = ctx.of("webhooks");
  const types = webhooks.col("endpoints", "eventTypes");

  const former = sqlString(
    `{status.*,${RENAMED.map(([from]) => from).join(",")}}`,
  );

  const arms = [
    ...RENAMED.map(
      ([from, verb]) =>
        `when ${sqlString(from)} then ${sqlString(`{${names.map((name) => `${name}.${verb}`).join(",")}}`)}::text[]`,
    ),
    `when 'status.*' then ${sqlString(`{${names.flatMap((name) => RENAMED.map(([, verb]) => `${name}.${verb}`)).join(",")}}`)}::text[]`,
  ].join("\n      ");

  return `update ${webhooks.table("endpoints")} e
set ${types} = (
  select array_agg(distinct x.name order by x.name)
  from unnest(e.${types}) t(type)
  cross join lateral unnest(case t.type
      ${arms}
      else array[t.type]
    end) x(name)
)
where e.${types} && ${former}::text[];`;
}

/**
 * Version 5 names a machine's events after its record: `deal.status_changed`
 * instead of `status.changed` (ADR 1421).
 */
export const EVENT_NAMES_UPGRADE: BlockSqlUpgrade = {
  from: 4,
  description:
    "Renames the events the stored automations and webhook endpoints name: status.changed becomes <record>.status_changed. A stored workflow definition with an event trigger keeps the old name: save it again with the new one. Outbox consumers take their types when they register, so change them in your code.",
  sql: (ctx) => {
    const names = machines(ctx).map((item) => item.name);

    return names.length === 0
      ? ""
      : [rulesSql(ctx, names), endpointsSql(ctx, names)]
          .filter((sql) => sql !== "")
          .join("\n");
  },
};
