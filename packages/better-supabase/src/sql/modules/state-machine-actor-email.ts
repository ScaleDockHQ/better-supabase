import type { BlockSqlUpgrade } from "../module-types.ts";

import {
  checkOnce,
  lowerCheck,
  lowercaseStep,
  ownedColumn,
  whenColumn,
} from "../codes.ts";

/** The check that keeps the status history's actor email in lower case. */
export const ACTOR_EMAIL_CHECK = "bsb_status_history_actor_email_lower";

/**
 * Version 3 to 4: lowercases the stored actor emails of the status history,
 * then adds the check new tables carry inline.
 */
export const actorEmailUpgrade: BlockSqlUpgrade = {
  from: 3,
  description:
    "Lowercases the stored actor emails of the status history and checks them",
  sql: (ctx) =>
    ctx.manages && ctx.hasTable("history")
      ? [
          lowercaseStep(ctx, "history", "actorEmail"),
          ownedColumn(ctx, "history", "actorEmail") === undefined
            ? ""
            : whenColumn(
                ctx,
                "history",
                ctx.colName("history", "actorEmail"),
                checkOnce(
                  ctx.table("history"),
                  ACTOR_EMAIL_CHECK,
                  lowerCheck(ctx.col("history", "actorEmail")),
                ),
              ),
        ]
          .filter((sql) => sql !== "")
          .join("\n")
      : "",
};
