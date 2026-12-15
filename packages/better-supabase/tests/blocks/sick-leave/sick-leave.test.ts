import { describe, expect, it } from "vitest";

import { createSickLeave } from "../../../src/blocks/sick-leave/index.ts";
import { fieldsTransport } from "../fields-transport.ts";

const AT = "2026-10-22T10:00:00Z";

const OPEN = {
  id: "k1",
  organizationId: "org-1",
  userId: "u1",
  startedOn: "2026-12-23",
  expectedReturnOn: null,
  returnedOn: null,
  status: "open",
  absenceBps: 10_000,
  note: null,
  reportedBy: null,
  updates: [
    {
      on: "2026-12-23",
      absenceBps: 10_000,
      expectedReturnOn: null,
      note: null,
    },
  ],
  createdAt: AT,
  updatedAt: AT,
};

const CLOSED = {
  ...OPEN,
  expectedReturnOn: "2026-12-30",
  returnedOn: "2026-12-31",
  status: "recovered",
  note: "reach by phone",
  reportedBy: "u2",
  updates: [
    {
      on: "2026-12-23",
      absenceBps: 10_000,
      expectedReturnOn: null,
      note: null,
    },
    {
      on: "2026-12-28",
      absenceBps: 5000,
      expectedReturnOn: "2026-12-30",
      note: "half days",
    },
  ],
  fields: { x: 1 },
};

function client() {
  const transport = fieldsTransport({
    report_sick: () => OPEN,
    update_sick_leave: () => CLOSED,
    recover_sick_leave: () => CLOSED,
    get_sick_leave_case: () => CLOSED,
    list_sick_leave: () => [CLOSED, OPEN],
    sick_leave_days: () => ({
      caseId: "k1",
      calendarDays: 8,
      workingDays: 5,
      publicHolidays: 1,
    }),
  });

  return { transport, sick: createSickLeave({ transport, tenant: "org-1" }) };
}

const day = (text: string) => Temporal.PlainDate.from(text);

describe("sick leave", () => {
  it("reports with defaults and with every option", async () => {
    const { transport, sick } = client();
    const bare = await sick.report();

    await sick.report({
      userId: "u2",
      startedOn: day("2026-12-23"),
      expectedReturnOn: day("2026-12-30"),
      absenceBps: 5000,
      note: "reach by phone",
    });

    expect(bare.ok && bare.data.expectedReturnOn).toBeUndefined();
    expect(bare.ok && bare.data.updates[0]?.note).toBeUndefined();
    expect(transport.calls[0]?.[1]).toMatchObject({
      absence_bps: 10_000,
      user_id: null,
      started_on: null,
    });
    expect(transport.calls[1]?.[1]).toMatchObject({
      absence_bps: 5000,
      started_on: "2026-12-23",
    });
  });

  it("updates, recovers and reads", async () => {
    const { transport, sick } = client();

    const changed = await sick.update({
      caseId: "k1",
      absenceBps: 5000,
      expectedReturnOn: day("2026-12-30"),
      note: "half days",
      on: day("2026-12-28"),
    });

    await sick.update({ caseId: "k1" });

    const back = await sick.recover({
      caseId: "k1",
      returnedOn: day("2026-12-31"),
    });

    await sick.recover({ caseId: "k1" });
    const found = await sick.get("k1");

    expect(changed.ok && changed.data.updates[1]?.absenceBps).toBe(5000);
    expect(back.ok && back.data.returnedOn?.toString()).toBe("2026-12-31");
    expect(back.ok && back.data.reportedBy).toBe("u2");
    expect(found.ok && found.data.fields).toEqual({ x: 1 });
    expect(transport.calls[1]?.[1]).toMatchObject({
      absence_bps: null,
      on_date: null,
    });
  });

  it("lists and counts days", async () => {
    const { transport, sick } = client();
    const listed = await sick.list({ status: "open", userId: "u1" });
    await sick.list();
    const days = await sick.days({ caseId: "k1", country: "DE", region: "BY" });
    await sick.days({ caseId: "k1" });

    expect(listed.ok && listed.data).toHaveLength(2);
    expect(days.ok && days.data.workingDays).toBe(5);
    expect(transport.calls[0]?.[1]).toMatchObject({ status: "open" });
    expect(transport.calls[1]?.[1]).toMatchObject({ status: null });
  });

  it("needs a tenant", async () => {
    const sick = createSickLeave({ transport: fieldsTransport({}) });
    const result = await sick.report();

    expect(!result.ok && result.error.hint).toBe("TENANT_REQUIRED");
  });
});
