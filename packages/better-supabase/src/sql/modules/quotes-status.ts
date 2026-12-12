import type { BlockSqlContext } from "../context.ts";

/**
 * The statuses in which a quote's lines and discounts can change: draft and
 * changes requested, and with `options.workingCopy` also a sent one (and a
 * declined one with `options.resend`).
 */
export function quoteOpenStatuses(
  ctx: BlockSqlContext,
  resend: boolean = ctx.flag("resend", false),
): readonly string[] {
  const declined = resend ? ["rejected", "withdrawn", "expired"] : [];

  return workingCopyOn(ctx)
    ? ["draft", "changes_requested", "sent", "viewed", ...declined]
    : ["draft", "changes_requested"];
}

/**
 * `blocks.quotes.options.workingCopy`: staff edit a sent quote while the
 * customer keeps seeing its last published version, and sending publishes the
 * next one on the same link.
 */
export function workingCopyOn(ctx: BlockSqlContext): boolean {
  const on = ctx.flag("workingCopy", false);

  if (on && !ctx.has("quotes", "unpublishedChanges")) {
    throw new TypeError(
      "blocks.quotes.options.workingCopy needs the quotes table's unpublishedChanges column",
    );
  }

  return on;
}
