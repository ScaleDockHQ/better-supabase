import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlUpgrade } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import {
  checkOnce,
  codeStep,
  columnCheck,
  E164_PATTERN,
  lowerCheck,
  lowercaseStep,
  matches,
  normalizedPhone,
  ownedColumn,
  whenColumn,
} from "../codes.ts";
import { bsbConstraintName } from "../policy-names.ts";

const e164 = (column: string): string => matches(column, E164_PATTERN);

// Block-scoped, so it keeps its name when `entities` renames the table.
const IBAN_CHECK = "bsb_employees_iban_valid";

/**
 * The check that keeps `column` an IBAN in upper case without spaces whose ISO
 * 7064 check digits hold, through the prelude's `validate_iban`. A null IBAN
 * passes: `validate_iban(null)` is false, not null.
 */
const ibanCheck = (column: string): string =>
  `${column} is null or (${column} = upper(${column}) and ${column} !~ '\\s' and better_supabase.validate_iban(${column}))`;

/**
 * Emails in lower case and the private phone number in E.164. The write
 * functions normalize each value first.
 */
export function employeeCodeChecks(ctx: BlockSqlContext): string {
  return [
    columnCheck(
      ctx,
      "employees",
      "email",
      "bsb_employees_email_lower",
      lowerCheck,
    ),
    columnCheck(
      ctx,
      "privateDetails",
      "personalEmail",
      "bsb_employees_personal_email_lower",
      lowerCheck,
    ),
    columnCheck(
      ctx,
      "privateDetails",
      "phone",
      "bsb_employees_phone_e164",
      e164,
    ),
    columnCheck(ctx, "privateDetails", "iban", IBAN_CHECK, ibanCheck),
  ]
    .filter((sql) => sql !== "")
    .map((sql) => `\n${sql}`)
    .join("");
}

/**
 * Version 2 to 3: lowercases stored emails and moves private phone numbers to
 * E.164, clearing one that can't be read as a number, before the checks are
 * added.
 */
export const employeeCodesUpgrade: BlockSqlUpgrade = {
  from: 2,
  description:
    "Lowercases stored employee emails and normalizes private phone numbers to E.164, then adds their checks",
  sql: (ctx) =>
    [
      lowercaseStep(ctx, "employees", "email"),
      lowercaseStep(ctx, "privateDetails", "personalEmail"),
      codeStep(ctx, {
        table: "privateDetails",
        column: "phone",
        name: "bsb_employees_phone_e164",
        nullable: true,
        normalize: normalizedPhone,
        check: e164,
      }),
    ]
      .filter((sql) => sql !== "")
      .join("\n"),
};

/**
 * Version 3 to 4: the IBAN check moves from a pattern to `validate_iban`, which
 * also checks the check digits. Stored values stay as they are: the old pattern
 * check is dropped and the new one is added `not valid`, so only new writes are
 * checked.
 */
export const employeeIbanUpgrade: BlockSqlUpgrade = {
  from: 3,
  description:
    "Checks private IBANs with validate_iban instead of a pattern; stored values stay, and the check is added not valid",
  sql: (ctx) => {
    const c = ownedColumn(ctx, "privateDetails", "iban");

    if (c === undefined) {
      return "";
    }

    const table = ctx.table("privateDetails");
    const column = ctx.colName("privateDetails", "iban");

    // The pattern check was declared inline, and the render named it
    // `bsb_<table>_<column>_check`.
    const inline = bsbConstraintName(
      `${ctx.tableName("privateDetails").name}_${column}_check`,
    );

    const drops = `alter table ${table} drop constraint if exists ${sqlIdent(inline)};`;

    return whenColumn(
      ctx,
      "privateDetails",
      column,
      `${drops}
${checkOnce(table, IBAN_CHECK, ibanCheck(c), { notValid: true })}`,
    );
  },
};
