import type { AuditedTable } from "../sql/layout-types.ts";

import { GAP, codeOf, factsOf } from "./schema-reader/index.ts";

/**
 * The tables `files` register with `better_supabase.audit(...)`, a static
 * `create trigger bsb_audit ... execute function
 * better_supabase.audit_row_change('{...}')`, or the `bsb_audit_stmt_*`
 * statement triggers, in file order: a later registration for the same table
 * replaces the earlier one, `unaudit(...)` or a `drop table` removes it, and
 * `alter table ... rename to` moves it to the new name. Calls with non-literal
 * arguments are skipped. The files are read first with `primeSchemaFacts`.
 */
export function auditRegistrations(
  files: readonly { readonly text: string }[],
): AuditedTable[] {
  const tables = new Map<string, AuditedTable>();

  for (const file of files) {
    for (const event of factsOf(file.text).audits) {
      switch (event.kind) {
        case "register": {
          tables.set(event.target, {
            target: event.target,
            ignore: event.ignore,
            redact: event.redact,
          });

          break;
        }

        case "unregister":
        case "drop": {
          tables.delete(event.target);

          break;
        }

        case "rename": {
          const entry = tables.get(event.target);

          if (entry !== undefined) {
            tables.delete(event.target);
            tables.set(event.to, { ...entry, target: event.to });
          }

          break;
        }

        default: {
          const unreachable: never = event;

          throw new Error(`Unknown audit fact ${JSON.stringify(unreachable)}`);
        }
      }
    }
  }

  return [...tables.values()].toSorted((a, b) =>
    a.target < b.target ? -1 : a.target > b.target ? 1 : 0,
  );
}

/**
 * Text a registration or an `unaudit` needs: a `better_supabase.audit` or
 * `unaudit` call, or a `bsb_audit` trigger. `u&"` marks a Unicode-escaped name,
 * which a substring test cannot see through.
 */
const REGISTERS = /better_supabase"?\s*\.\s*"?(?:un)?audit\b|\bbsb?_audit|u&"/i;

const DROP = /\bdrop\b/i;
const TABLE = /\btable\b/i;
const RENAME = /\brename\b/i;

/**
 * Whether a file can hold an event `auditRegistrations` reads. A cheap test on
 * the whole text before it is scanned (`statementChangesAudits` decides per
 * statement); it can keep a file that does not matter, never drop one that
 * does.
 *
 * @param text - A file's contents.
 * @returns Whether to read it.
 */
export const mayChangeAudits = (text: string): boolean =>
  REGISTERS.test(text) ||
  (DROP.test(text) && TABLE.test(text)) ||
  RENAME.test(text);

/** A top-level `select`, where `auditCalls` reads `audit` and `unaudit`. */
const CALL =
  /^(?:select|with|\()[\s\S]*better_supabase"?\s*\.\s*"?(?:un)?audit\b/i;

/** A `bsb_audit` trigger created or dropped (`auditTrigger`, `dropsOf`). */
const TRIGGER = new RegExp(
  `^(?:create${GAP}(?:or${GAP}replace${GAP})?(?:constraint${GAP})?|drop${GAP})trigger${GAP}(?:if${GAP}exists${GAP})?"?bsb?_audit`,
  "i",
);

/** A `drop table`, alone or in a `do` block (`dropsOf`, `doBlockDrops`). */
const DROP_TABLE = new RegExp(
  `^(?:drop${GAP}table\\b|do\\b[\\s\\S]*\\bdrop${GAP}table\\b)`,
  "i",
);

/** An `alter table ... rename to` (the `RenameStmt` of a table). */
const RENAME_TABLE = new RegExp(`^alter\\b[\\s\\S]*\\brename${GAP}to\\b`, "i");

/**
 * Whether one statement, as `excerptOf` gives it, can be an event
 * `auditRegistrations` reads: an `audit` or `unaudit` call, a `bsb_audit`
 * trigger created or dropped, a `drop table` (in a `do` block too) or a table
 * rename. `u&"` marks a Unicode-escaped name, which these tests cannot see
 * through, so such a statement is kept.
 *
 * @param statement - One raw statement.
 * @returns Whether to keep it.
 */
export function statementChangesAudits(statement: string): boolean {
  const code = codeOf(statement);

  return (
    CALL.test(code) ||
    TRIGGER.test(code) ||
    DROP_TABLE.test(code) ||
    RENAME_TABLE.test(code) ||
    /u&"/i.test(code)
  );
}

/** Names `statementChangesAudits` in the reader's store of excerpts. */
export const AUDIT_EXCERPT = "audit-1";
