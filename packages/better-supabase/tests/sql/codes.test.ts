import { describe, expect, it } from "vitest";

import {
  checkOnce,
  normalizedLocale,
  normalizedPhone,
  timeZoneFunction,
  validLocale,
} from "../../src/sql/codes.ts";
import { moduleBody } from "../../src/sql/render.ts";
import { upgradePlan } from "../../src/sql/upgrade.ts";

const upgrade = (
  module: string,
  version: number,
  options: Record<string, unknown> = {},
): string => {
  const [plan] = upgradePlan([{ module, version }], {
    modules: { [module]: { options } },
  });

  return plan?.steps.map((step) => step.sql).join("\n") ?? "";
};

const body = (module: string): string =>
  moduleBody(module, { modules: { [module]: {} } }) ?? "";

describe("code helpers", () => {
  it("strips separators from a phone number and reads 00 as +", () => {
    expect(normalizedPhone("x")).toBe(
      String.raw`nullif(regexp_replace(regexp_replace(x, '[[:space:]().-]', '', 'g'), '^00', '+'), '')`,
    );
  });

  it("lowercases a tag's language subtag and swaps _ for -", () => {
    expect(normalizedLocale("x")).toContain(
      "lower(split_part(replace(trim(x), '_', '-'), '-', 1))",
    );
    expect(validLocale("x")).toContain(
      "case when n.tag ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$' then n.tag end",
    );
  });

  it("checks time zones through a stable function the client roles run", () => {
    const sql = timeZoneFunction('"s"."is_zone"');

    expect(sql).toContain("stable");
    expect(sql).toContain("pg_catalog.pg_timezone_names");
    expect(sql).toContain(
      'grant execute on function "s"."is_zone"(text) to authenticated, service_role;',
    );
  });

  it("adds a check only when the table lacks it", () => {
    expect(checkOnce('"s"."t"', "c", "x > 0", { notValid: true })).toBe(
      `if not exists (select 1 from pg_catalog.pg_constraint k where k.conrelid = '"s"."t"'::regclass and k.conname = 'c') then
alter table "s"."t" add constraint "c"
  check (x > 0) not valid;
end if;`,
    );
  });
});

describe("code checks on block columns", () => {
  it("keeps party phones in E.164, countries upper case and emails lower case", () => {
    const sql = body("contacts");

    expect(sql).toContain(
      String.raw`add constraint "bsb_contacts_people_phone_e164"
  check ("phone" ~ '^\+[1-9][0-9]{1,14}$');`,
    );
    expect(sql).toContain(`add constraint "bsb_party_locations_country"`);
    expect(sql).toContain(
      `check ("channel" = 'email' is not true or "address" = lower("address")) not valid;`,
    );
    expect(sql).toContain("better_supabase.normalize_phone(");

    const step = upgrade("contacts", 3);

    expect(step).toContain(`"phone" = nullif(regexp_replace(`);
    expect(step).toContain(`set "country" = upper(trim("country"))`);
    expect(step).toContain(
      `o."address" = lower("better_supabase"."party_channels"."address")`,
    );
  });

  it("checks a workflow schedule's time zone through its function", () => {
    const sql = body("workflows");

    expect(sql).toContain(
      `check ("better_supabase"."is_workflow_time_zone"("timezone"))`,
    );
    expect(upgrade("workflows", 4)).toContain(
      `"bsb_workflow_schedules_time_zone"`,
    );
  });

  it("lowercases stored emails before checking them", () => {
    for (const [module, version, column] of [
      ["employees", 2, "email"],
      ["calendar", 1, "email"],
      ["referrals", 1, "referred_email"],
      ["moderation", 2, "notifier_email"],
      ["orders", 5, "email"],
      ["bookings", 1, "customer_email"],
      ["sequences", 2, "sequence_address"],
      ["mail-sync", 2, "from_address"],
      ["state-machine", 3, "actor_email"],
    ] as const) {
      expect(`${module}: ${upgrade(module, version)}`).toContain(
        `set "${column}" = lower("${column}")`,
      );
    }
  });

  it("checks language tags and currencies", () => {
    expect(body("inbox")).toContain(`"bsb_inbox_message_templates_language"`);
    expect(upgrade("inbox", 11)).toContain("not valid");
    expect(upgrade("activities", 4, { recordings: true })).toContain(
      `set "language" = null`,
    );
    expect(upgrade("activities", 4)).not.toContain("activity_recordings");
    expect(upgrade("content", 1)).toContain(`"bsb_content_entries_locale"`);
    expect(upgrade("document-templates", 1)).toContain(
      `"bsb_rendered_documents_language"`,
    );
    expect(upgrade("profiles", 3)).toContain(`set "locale" = null`);
  });
});
