import type { BlockSqlContext } from "../context.ts";

import { isRecord } from "../../core/guards.ts";
import { sqlIdent } from "../../core/template.ts";
import { DURATION } from "./approvals-policies.ts";

const WHERE = "blocks.forms.options";

const FORM_KEY = /^[a-z][a-z0-9_-]{0,62}$/;
const FUNCTION = /^[a-z_][a-z0-9_]*(\.[a-z_][a-z0-9_]*)?$/;

export const functionName = (name: string): string =>
  name.includes(".")
    ? name
        .split(".")
        .map((part) => sqlIdent(part))
        .join(".")
    : `public.${sqlIdent(name)}`;

/**
 * `options.handlers`: form key to `schema.function(submission_id uuid) returns
 * jsonb`.
 */
export function handlersOf(
  ctx: BlockSqlContext,
): readonly (readonly [string, string])[] {
  const raw = ctx.option("handlers");

  if (raw === undefined) {
    return [];
  }

  if (!isRecord(raw)) {
    throw new TypeError(
      `${WHERE}.handlers must map form keys to functions, such as { contact: "public.lead_from_submission" }`,
    );
  }

  return Object.entries(raw).map(([key, fn]) => {
    if (!FORM_KEY.test(key)) {
      throw new TypeError(`${WHERE}.handlers: "${key}" is not a form key`);
    }

    if (typeof fn !== "string" || !FUNCTION.test(fn)) {
      throw new TypeError(
        `${WHERE}.handlers.${key} must name a function, such as public.lead_from_submission`,
      );
    }

    return [key, fn] as const;
  });
}

export interface PublicLimit {
  readonly max: number;
  readonly period: string;
}

/** `options.publicLimit`: public submissions per form and caller, or `false`. */
export function publicLimitOf(ctx: BlockSqlContext): PublicLimit | undefined {
  const raw = ctx.option("publicLimit");

  if (raw === false) {
    return undefined;
  }

  if (raw === undefined) {
    return { max: 20, period: "PT1H" };
  }

  const max = isRecord(raw) ? raw["max"] : undefined;
  const period = isRecord(raw) ? raw["period"] : undefined;

  if (
    typeof max !== "number" ||
    !Number.isInteger(max) ||
    max < 1 ||
    typeof period !== "string" ||
    !DURATION.test(period)
  ) {
    throw new TypeError(
      `${WHERE}.publicLimit must be false or { max, period } with a whole max and an ISO 8601 period such as PT1H`,
    );
  }

  return { max, period };
}
