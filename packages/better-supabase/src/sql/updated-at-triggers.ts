import type { BlockSqlContext } from "./context.ts";

import { createTrigger } from "./emit/trigger.ts";
import { closingParen, NAME, qualified, withoutComments } from "./text-edit.ts";

const escape = (text: string): string =>
  text.replaceAll(/[.*+?^${}()|[\]\\]/g, String.raw`\$&`);

/** The qualified names of the tables `source` creates. */
function createdTables(source: string): ReadonlySet<string> {
  const head = new RegExp(
    String.raw`\bcreate\s+(?:unlogged\s+)?table\s+(?:if\s+not\s+exists\s+)?(${NAME}(?:\s*\.\s*${NAME})?)\s*\(`,
    "gi",
  );

  const created = new Set<string>();

  for (const match of source.matchAll(head)) {
    const open = match.index + match[0].length - 1;

    if (closingParen(source, open) !== -1) {
      created.add(qualified(match[1]!));
    }
  }

  return created;
}

/** The tables `source` already gives a `bsb_updated_at` trigger. */
function stampedTables(source: string): ReadonlySet<string> {
  const trigger = new RegExp(
    String.raw`\bcreate\s+(?:or\s+replace\s+)?trigger\s+"?bsb_updated_at"?\s+before\s+[\w\s]+?\bon\s+(${NAME}(?:\s*\.\s*${NAME})?)`,
    "gi",
  );

  return new Set(
    [...source.matchAll(trigger)].map((match) => qualified(match[1]!)),
  );
}

/**
 * Adds the shared `bsb_updated_at` trigger to every table the module creates
 * that has an `updated_at` column, when the `updated-at` module is installed.
 * The ScaleDock data conventions keep `updated_at` current with one shared
 * trigger, so a write that skips the block's functions (the service role, an
 * app's own SQL) still stamps it (ADR 1340). A module that already renders the
 * trigger for a table keeps its own.
 */
export function applyUpdatedAtTriggers(
  sql: string,
  ctx: BlockSqlContext,
): string {
  if (
    ctx.module === "updated-at" ||
    !ctx.installedModules.includes("updated-at")
  ) {
    return sql;
  }

  const candidates = Object.entries(ctx.names.tables).filter(
    ([logical, spec]) =>
      spec.columns["updatedAt"] !== undefined &&
      !ctx.appViews.includes(logical) &&
      ctx.hasTable(logical) &&
      ctx.has(logical, "updatedAt"),
  );

  if (candidates.length === 0) {
    return sql;
  }

  const source = withoutComments(sql);
  const created = createdTables(source);
  const stamped = stampedTables(source);

  const triggers = candidates.flatMap(([logical]) => {
    const table = ctx.table(logical);
    const key = qualified(table);
    const column = ctx.col(logical, "updatedAt");

    const typed = new RegExp(
      String.raw`(?:^|[\s(,])"?${escape(column.replaceAll('"', ""))}"?\s+timestamptz\b`,
      "i",
    );

    return !created.has(key) || stamped.has(key) || !typed.test(source)
      ? []
      : [
          createTrigger({
            name: "bsb_updated_at",
            timing: "before",
            events: ["update"],
            table,
            fn: "better_supabase.set_updated_at",
            args: [`'${column.replaceAll('"', "")}'`],
          }),
        ];
  });

  return triggers.length === 0 ? sql : `${sql}\n${triggers.join("\n")}\n`;
}
