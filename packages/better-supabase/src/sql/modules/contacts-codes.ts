import type { BlockSqlContext } from "../context.ts";
import type { BlockSqlUpgrade } from "../module-types.ts";

import {
  codeStep,
  columnCheck,
  COUNTRY_PATTERN,
  E164_PATTERN,
  lowerCheck,
  lowercaseStep,
  lowerIsFree,
  matches,
  normalizedCode,
  normalizedPhone,
} from "../codes.ts";

const e164 = (column: string): string => matches(column, E164_PATTERN);
const country = (column: string): string => matches(column, COUNTRY_PATTERN);

/** Applies to the email rows of a table with a `channel` column. */
const onEmail = (ctx: BlockSqlContext, table: string): string =>
  `${ctx.col(table, "channel")} = 'email'`;

const emailOnly =
  (ctx: BlockSqlContext, table: string) =>
  (column: string): string =>
    `${onEmail(ctx, table)} is not true or ${lowerCheck(column)}`;

/**
 * The checks that keep the parties' codes in their standard form: phone numbers
 * in E.164, countries as ISO 3166-1 alpha-2 in upper case, and email addresses
 * in lower case. The write functions normalize each value first.
 */
export function contactCodeChecks(ctx: BlockSqlContext): string {
  return [
    columnCheck(ctx, "people", "phone", "bsb_contacts_people_phone_e164", e164),
    columnCheck(
      ctx,
      "companies",
      "phone",
      "bsb_contacts_companies_phone_e164",
      e164,
    ),
    columnCheck(
      ctx,
      "companies",
      "billingEmail",
      "bsb_contacts_companies_billing_email_lower",
      lowerCheck,
    ),
    columnCheck(
      ctx,
      "locations",
      "country",
      "bsb_party_locations_country",
      country,
    ),
    columnCheck(
      ctx,
      "channels",
      "address",
      "bsb_party_channels_email_lower",
      emailOnly(ctx, "channels"),
      { notValid: true },
    ),
    columnCheck(
      ctx,
      "identities",
      "address",
      "bsb_contacts_person_identities_email_lower",
      emailOnly(ctx, "identities"),
      { notValid: true },
    ),
  ]
    .filter((sql) => sql !== "")
    .map((sql) => `\n${sql}`)
    .join("");
}

/**
 * Version 3 to 4: phone numbers move to E.164 (a number that can't be read as
 * one is cleared), countries to upper case (one that still isn't two letters is
 * cleared), and email addresses to lower case, before the checks above are
 * added.
 */
export const contactCodesUpgrade: BlockSqlUpgrade = {
  from: 3,
  description:
    "Normalizes stored phone numbers to E.164, countries to upper case and emails to lower case, then adds their checks",
  sql: (ctx) =>
    [
      ...(["people", "companies"] as const).map((table) =>
        codeStep(ctx, {
          table,
          column: "phone",
          name: `bsb_contacts_${table}_phone_e164`,
          nullable: true,
          normalize: normalizedPhone,
          check: e164,
        }),
      ),
      codeStep(ctx, {
        table: "locations",
        column: "country",
        name: "bsb_party_locations_country",
        nullable: true,
        normalize: normalizedCode,
        check: country,
      }),
      lowercaseStep(ctx, "companies", "billingEmail"),
      ctx.hasTable("channels")
        ? lowercaseStep(
            ctx,
            "channels",
            "address",
            `${onEmail(ctx, "channels")} and ${lowerIsFree(ctx, "channels", "address", ["tenant", "party", "channel"])}`,
          )
        : "",
      ctx.hasTable("identities")
        ? lowercaseStep(
            ctx,
            "identities",
            "address",
            `${onEmail(ctx, "identities")} and ${lowerIsFree(ctx, "identities", "address", ["tenant", "channel"])}`,
          )
        : "",
    ]
      .filter((sql) => sql !== "")
      .join("\n"),
};
