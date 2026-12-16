import type { StateMachineEvents } from "../../blocks/state-machine/events.ts";
import type { BlockSqlContext, BlockSqlEvents } from "../context.ts";
import type { BlockSqlUpgrade } from "../module-types.ts";
import type { Machine } from "./state-machine-options.ts";

import { sqlString } from "../../core/template.ts";
import { machines, otherRecorder } from "./state-machine-options.ts";

const SUBJECT = ["organizationId", "subjectType", "subjectId", "id"] as const;

/** Recorded for the machine's own entity: `deal.status_changed`. */
export const EVENTS: BlockSqlEvents<StateMachineEvents<"*", "*">> = {
  "*.status_changed": {
    subject: "statuses",
    payload: [...SUBJECT, "from", "to", "transition", "reason"],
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

/**
 * `column` of `table` with the old names in its type patterns replaced. A
 * pattern stood for every machine, so it gets each one's event.
 */
function patternsSql(
  names: readonly string[],
  table: string,
  column: string,
): string {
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

  return `update ${table} e
set ${column} = (
  select array_agg(distinct x.name order by x.name)
  from unnest(e.${column}) t(type)
  cross join lateral unnest(case t.type
      ${arms}
      else array[t.type]
    end) x(name)
)
where e.${column} && ${former}::text[];`;
}

function endpointsSql(ctx: BlockSqlContext, names: readonly string[]): string {
  if (!managed(ctx, "webhooks")) {
    return "";
  }

  const webhooks = ctx.of("webhooks");

  return patternsSql(
    names,
    webhooks.table("endpoints"),
    webhooks.col("endpoints", "eventTypes"),
  );
}

/**
 * The stored events a consumer has yet to pass, and the dead letters an app may
 * send again. Without this they reach no rule, endpoint or consumer, which all
 * know the new name only. Events every consumer passed keep the old name. A
 * change that the record's own block recorded too is left alone: renamed, it
 * would arrive twice.
 */
function eventsSql(ctx: BlockSqlContext, list: readonly Machine[]): string {
  if (!managed(ctx, "outbox")) {
    return "";
  }

  const outbox = ctx.of("outbox");
  const e = (logical: string): string => `e.${outbox.col("events", logical)}`;

  const k = (logical: string): string =>
    `k.${outbox.col("consumers", logical)}`;

  const x = (logical: string): string => outbox.col("deadLetters", logical);

  const ordered = outbox.has("events", "xid");

  const waiting = ordered
    ? `(${e("xid")}, ${e("position")}) > (${k("cursorXid")}, ${k("cursor")})`
    : `${e("position")} > ${k("cursor")}`;

  const names = list.map((item) => item.name);

  // Only a block's functions recorded a change before version 5, not the trigger
  // of a machine a block declares.
  const stored = list
    .filter((item) => otherRecorder(ctx, item) !== "functions")
    .map((item) => item.name);

  const updates = RENAMED.flatMap(([from, verb]) => {
    const renamed = verb === "status_changed" ? stored : names;

    if (renamed.length === 0) {
      return [];
    }

    const types = sqlString(`{${renamed.join(",")}}`);

    return [
      `update ${outbox.table("events")} e
set ${outbox.col("events", "type")} = ${e("payload")} ->> 'subjectType' || ${sqlString(`.${verb}`)},
  ${outbox.col("events", "payload")} = ${e("payload")} || jsonb_build_object('id', ${e("payload")} -> 'subjectId')
where ${e("type")} = ${sqlString(from)} and ${e("payload")} ->> 'subjectType' = any (${types}::text[])
  and exists (select 1 from ${outbox.table("consumers")} k where ${waiting});`,
      `update ${outbox.table("deadLetters")} x
set ${x("type")} = x.${x("event")} #>> '{payload,subjectType}' || ${sqlString(`.${verb}`)},
  ${x("event")} = x.${x("event")} || jsonb_build_object(
    'type', x.${x("event")} #>> '{payload,subjectType}' || ${sqlString(`.${verb}`)},
    'payload', x.${x("event")} -> 'payload' || jsonb_build_object('id', x.${x("event")} #> '{payload,subjectId}'))
where x.${x("type")} = ${sqlString(from)} and x.${x("event")} #>> '{payload,subjectType}' = any (${types}::text[]);`,
    ];
  });

  return [
    ...updates,
    patternsSql(
      names,
      outbox.table("consumers"),
      outbox.col("consumers", "types"),
    ),
  ].join("\n");
}

/**
 * Version 5 names a machine's events after its record: `deal.status_changed`
 * instead of `status.changed` (ADR 1421).
 */
export const EVENT_NAMES_UPGRADE: BlockSqlUpgrade = {
  from: 4,
  description:
    "Renames the events the stored automations, webhook endpoints and outbox consumers name, and the stored events a consumer has yet to pass: status.changed becomes <record>.status_changed. A stored workflow definition with an event trigger keeps the old name: save it again with the new one. Outbox consumers take their types from your code when they register, so change them there too.",
  sql: (ctx) => {
    const list = machines(ctx);
    const names = list.map((item) => item.name);

    return names.length === 0
      ? ""
      : [rulesSql(ctx, names), endpointsSql(ctx, names), eventsSql(ctx, list)]
          .filter((sql) => sql !== "")
          .join("\n");
  },
};
