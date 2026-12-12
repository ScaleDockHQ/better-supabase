import { describe, expect, it } from "vitest";

import { createPublicHolidays } from "../../../src/blocks/public-holidays/index.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-10-22T10:00:00Z";

const CALENDAR = {
  id: "c1",
  organizationId: "org-1",
  country: "DE",
  region: "BY",
  name: "Bavaria",
  holidays: "14",
  added: "3",
  createdAt: AT,
};

const NATIONAL = {
  ...CALENDAR,
  region: null,
  added: undefined,
  fields: { a: 1 },
};

function client() {
  const transport = fieldsTransport({
    save_holiday_calendar: () => CALENDAR,
    seed_public_holidays: () => NATIONAL,
    upsert_public_holiday: () => ({ on: "2026-06-01", name: "Company day" }),
    delete_public_holiday: () => true,
    list_holiday_calendars: () => [CALENDAR, NATIONAL],
    public_holiday_on: (args) =>
      args["country"] === "DE"
        ? { on: "2026-12-25", isHoliday: true, name: "Christmas Day" }
        : { on: "2026-12-26", isHoliday: false, name: null },
    list_public_holidays: () => [
      { on: "2026-12-25", name: "Christmas Day" },
      { on: "2026-12-26", name: "Second Christmas Day" },
    ],
  });

  return {
    transport,
    holidays: createPublicHolidays({ transport, tenant: "org-1" }),
  };
}

const day = (text: string) => Temporal.PlainDate.from(text);

describe("public holidays", () => {
  it("saves and seeds calendars", async () => {
    const { transport, holidays } = client();

    const saved = await holidays.saveCalendar({
      country: "DE",
      region: "BY",
      name: "Bavaria",
    });

    const seeded = await holidays.seed({ country: "DE" });

    expect(saved.ok && saved.data.region).toBe("BY");
    expect(saved.ok && saved.data.holidays).toBe(14);
    expect(saved.ok && saved.data.added).toBe(3);
    expect(seeded.ok && seeded.data.region).toBeUndefined();
    expect(seeded.ok && seeded.data.added).toBeUndefined();
    expect(seeded.ok && seeded.data.fields).toEqual({ a: 1 });
    expect(transport.calls[0]?.[1]).toMatchObject({
      tenant: "org-1",
      country: "DE",
      region: "BY",
    });
    expect(transport.calls[1]?.[1]).toMatchObject({ region: null });
  });

  it("edits days and lists calendars", async () => {
    const { transport, holidays } = client();

    const added = await holidays.upsertHoliday({
      calendarId: "c1",
      on: day("2026-06-01"),
      name: "Company day",
    });

    const removed = await holidays.deleteHoliday({
      calendarId: "c1",
      on: day("2026-06-01"),
    });

    const calendars = await holidays.calendars();

    expect(added.ok && added.data.on.toString()).toBe("2026-06-01");
    expect(removed.ok && removed.data).toBe(true);
    expect(calendars.ok && calendars.data).toHaveLength(2);
    expect(transport.calls[0]?.[1]).toMatchObject({ on_date: "2026-06-01" });
  });

  it("looks a day and a range up", async () => {
    const { holidays } = client();

    const yes = await holidays.holidayOn({
      on: day("2026-12-25"),
      country: "DE",
    });

    const no = await holidays.holidayOn({
      on: day("2026-12-26"),
      country: "NL",
      region: "NH",
    });

    const range = await holidays.holidays({
      from: day("2026-12-01"),
      to: day("2026-12-31"),
      country: "DE",
    });

    expect(yes.ok && yes.data.name).toBe("Christmas Day");
    expect(no.ok && no.data.isHoliday).toBe(false);
    expect(no.ok && no.data.name).toBeUndefined();
    expect(range.ok && range.data).toHaveLength(2);
  });

  it("needs a tenant", async () => {
    const holidays = createPublicHolidays({ transport: fieldsTransport({}) });
    const result = await holidays.calendars();

    expect(!result.ok && result.error.hint).toBe("TENANT_REQUIRED");
  });
});
