import type { BlockSqlContext } from "./context.ts";

const INTERVAL = /^\d{1,5} (?:hour|day|week|month|year)s?$/u;

/**
 * How long an option that is `true` or `{ keepFor }` keeps its rows, or
 * `undefined` when the option is off.
 */
export function keepForOf(
  ctx: BlockSqlContext,
  option: string,
  fallback: string,
): string | undefined {
  const raw: unknown = ctx.option(option);

  if (raw === undefined || raw === false) {
    return undefined;
  }

  if (raw === true) {
    return fallback;
  }

  const keep =
    typeof raw === "object" && raw !== null && "keepFor" in raw
      ? raw.keepFor
      : undefined;

  if (typeof keep !== "string" || !INTERVAL.test(keep)) {
    throw new TypeError(
      `blocks['${ctx.module}'].options.${option} is true or { keepFor } with an interval such as "${fallback}" (got ${JSON.stringify(raw)})`,
    );
  }

  return keep;
}
