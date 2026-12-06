import type { BlockSqlContext } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { addCheck } from "../shared.ts";

/**
 * The rate's currency is an uppercase three-letter code (the client checks it
 * against ISO 4217) and is set when the rate is; a currency without a rate is
 * fine, such as an organization's default. Added once, so new and upgraded
 * tables carry the same named checks.
 */
export function rateChecks(ctx: BlockSqlContext): string {
  const entries = ctx.table("entries");
  const name = ctx.tableName("entries").name;
  const rate = ctx.col("entries", "rate");
  const currency = ctx.col("entries", "rateCurrency");

  return `${addCheck({
    table: entries,
    name: `${name}_rate_currency_check`,
    expression: `${currency} is null or ${currency} ~ '^[A-Z]{3}$'`,
  })}
alter table ${entries} drop constraint if exists ${sqlIdent(`${name}_rate_pair_check`)};
${addCheck({
  table: entries,
  name: `${name}_rate_needs_currency_check`,
  expression: `${rate} is null or ${currency} is not null`,
})}`;
}

/** The functions' signatures before the rate became minor units and a currency. */
const NUMERIC_SIGNATURES = {
  start_timer: (id: string) => `${id}, text, text, boolean, numeric, text`,
  log_time: (id: string) =>
    `${id}, timestamptz, timestamptz, text, text, boolean, numeric, text, uuid`,
};

export function dropNumericSignatures(ctx: BlockSqlContext): string {
  return Object.entries(NUMERIC_SIGNATURES)
    .flatMap(([name, types]) => [
      `drop function if exists ${ctx.fn(name)}(${types(ctx.idType)});`,
      `drop function if exists ${ctx.fn(name)}(${types(ctx.idType)}, jsonb);`,
    ])
    .join("\n");
}
