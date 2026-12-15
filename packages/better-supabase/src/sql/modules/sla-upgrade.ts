import type { BlockSqlContext } from "../context.ts";

import { percentToBpsStep, RUN_DEFERRED_TRIGGERS } from "../codes.ts";

/** Version 1 to 2: the warning and escalation shares are in basis points. */
export function bpsUpgrade(ctx: BlockSqlContext): string {
  const steps =
    ctx.hasTable("policies") && ctx.has("policies", "escalations")
      ? `update ${ctx.table("policies")} set ${ctx.col("policies", "escalations")} = (
  select jsonb_agg(case when s.step ? 'at' then (s.step - 'at') || jsonb_build_object('atBps', (s.step ->> 'at')::integer * 100) else s.step end order by s.position)
  from jsonb_array_elements(${ctx.col("policies", "escalations")}) with ordinality s (step, position)
)
where exists (select 1 from jsonb_array_elements(${ctx.col("policies", "escalations")}) s where s ? 'at');
${RUN_DEFERRED_TRIGGERS}`
      : "";

  return [
    percentToBpsStep(ctx, {
      table: "policies",
      was: "warn_at_percent",
      column: "warnAtBps",
      defaultBps: 8000,
      checks: (column) => [`${column} between 1 and 9999`],
    }),
    percentToBpsStep(ctx, {
      table: "escalations",
      was: "at_percent",
      column: "atBps",
      checks: () => [],
    }),
    steps,
  ]
    .filter((statement) => statement !== "")
    .join("\n");
}
