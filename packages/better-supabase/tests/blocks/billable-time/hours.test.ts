import { describe, expect, it } from "vitest";

import { createBillableTime } from "../../../src/blocks/billable-time/index.ts";

const AT = "2027-02-01T09:00:00Z";
const CUSTOMER = { type: "customer", id: "c1" };

const CARD = {
  id: "card-1",
  organizationId: "org-1",
  subjectType: "customer",
  subjectId: "c1",
  name: "Ten hours",
  hours: "10.00",
  usedSeconds: "3600",
  balanceSeconds: "32400",
  expiresOn: "2027-12-31",
  closedAt: null,
  createdBy: "u1",
  createdAt: AT,
};

const BARE_CARD = {
  ...CARD,
  id: "card-2",
  subjectType: null,
  subjectId: null,
  expiresOn: null,
  closedAt: AT,
  createdBy: null,
};

const APPROVAL = {
  id: "ap-1",
  organizationId: "org-1",
  subjectType: "customer",
  subjectId: "c1",
  status: "approved",
  note: "March hours",
  requestedBy: "u1",
  requestedAt: AT,
  decidedBy: "u2",
  decidedAt: AT,
  decisionNote: "fine",
  entryIds: ["e1", "e2"],
  seconds: "7200",
};

const PENDING = {
  ...APPROVAL,
  id: "ap-2",
  subjectType: null,
  subjectId: null,
  status: "pending",
  note: null,
  requestedBy: null,
  decidedBy: null,
  decidedAt: null,
  decisionNote: null,
  entryIds: [],
  seconds: 0,
};

function fakeTransport(results: Record<string, unknown>) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    transport: {
      call(
        _schema: string,
        fn: string,
        args: Readonly<Record<string, unknown>>,
      ) {
        calls.push([fn, { ...args }]);

        return Promise.resolve(results[fn]);
      },
    },
  };
}

describe("hours cards", () => {
  it("sells a card on a customer and reads its balance", async () => {
    const fake = fakeTransport({ create_hours_card: CARD });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const card = await time
      .createHoursCard({
        hours: 10,
        name: "Ten hours",
        subject: CUSTOMER,
        expiresOn: Temporal.PlainDate.from("2027-12-31"),
      })
      .orThrow();

    expect(fake.calls).toEqual([
      [
        "create_hours_card",
        {
          tenant: "org-1",
          attrs: {
            hours: 10,
            name: "Ten hours",
            subjectType: "customer",
            subjectId: "c1",
            expiresOn: "2027-12-31",
          },
        },
      ],
    ]);
    expect(card).toMatchObject({
      id: "card-1",
      subject: CUSTOMER,
      usedSeconds: 3600,
      balanceSeconds: 32_400,
      createdBy: "u1",
    });
    expect(card.expiresOn?.toString()).toBe("2027-12-31");
    expect(card).not.toHaveProperty("closedAt");
  });

  it("sends only the hours of a bare card and leaves out what it lacks", async () => {
    const fake = fakeTransport({
      create_hours_card: BARE_CARD,
      list_hours_cards: [CARD, BARE_CARD],
      close_hours_card: BARE_CARD,
    });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const card = await time.createHoursCard({ hours: 5 }).orThrow();
    const cards = await time.hoursCards().orThrow();

    const open = await time
      .hoursCards({ subject: CUSTOMER, openOnly: true, pageSize: 20 })
      .orThrow();

    const closed = await time.closeHoursCard("card-2").orThrow();

    expect(card).not.toHaveProperty("subject");
    expect(card).not.toHaveProperty("expiresOn");
    expect(card).not.toHaveProperty("createdBy");
    expect(card.closedAt?.toString()).toBe("2027-02-01T09:00:00Z");
    expect(cards.map((c) => c.id)).toEqual(["card-1", "card-2"]);
    expect(open).toHaveLength(2);
    expect(closed.id).toBe("card-2");
    expect(fake.calls).toEqual([
      ["create_hours_card", { tenant: "org-1", attrs: { hours: 5 } }],
      [
        "list_hours_cards",
        {
          tenant: "org-1",
          subject_type: null,
          subject_id: null,
          open_only: false,
          page_size: null,
        },
      ],
      [
        "list_hours_cards",
        {
          tenant: "org-1",
          subject_type: "customer",
          subject_id: "c1",
          open_only: true,
          page_size: 20,
        },
      ],
      ["close_hours_card", { card_id: "card-2" }],
    ]);
  });

  it("debits entries from a card and credits them back", async () => {
    const fake = fakeTransport({
      debit_hours_card: CARD,
      credit_hours_card: [CARD],
    });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const debited = await time
      .debitHoursCard({ cardId: "card-1", entryIds: ["e1"] })
      .orThrow();

    const credited = await time.creditHoursCard({ entryIds: ["e1"] }).orThrow();

    expect(debited.balanceSeconds).toBe(32_400);
    expect(credited.map((c) => c.id)).toEqual(["card-1"]);
    expect(fake.calls).toEqual([
      ["debit_hours_card", { card_id: "card-1", entry_ids: ["e1"] }],
      ["credit_hours_card", { tenant: "org-1", entry_ids: ["e1"] }],
    ]);
  });

  it("fails on a balance that is not a whole number of seconds", async () => {
    const fake = fakeTransport({
      close_hours_card: { ...CARD, balanceSeconds: "1.5" },
    });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const result = await time.closeHoursCard("card-1");

    expect(result.ok).toBe(false);
  });
});

describe("hours approvals", () => {
  it("asks a customer to approve hours and reads the answer", async () => {
    const fake = fakeTransport({
      request_hours_approval: APPROVAL,
      decide_hours_approval: APPROVAL,
    });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const requested = await time
      .requestHoursApproval({
        entryIds: ["e1", "e2"],
        subject: CUSTOMER,
        note: "March hours",
      })
      .orThrow();

    const decided = await time
      .decideHoursApproval({
        approvalId: "ap-1",
        decision: "approved",
        note: "fine",
      })
      .orThrow();

    expect(requested).toMatchObject({
      id: "ap-1",
      subject: CUSTOMER,
      status: "approved",
      note: "March hours",
      requestedBy: "u1",
      decidedBy: "u2",
      decisionNote: "fine",
      entryIds: ["e1", "e2"],
      seconds: 7200,
    });
    expect(decided.decidedAt?.toString()).toBe("2027-02-01T09:00:00Z");
    expect(fake.calls).toEqual([
      [
        "request_hours_approval",
        {
          tenant: "org-1",
          attrs: {
            entryIds: ["e1", "e2"],
            subjectType: "customer",
            subjectId: "c1",
            note: "March hours",
          },
        },
      ],
      [
        "decide_hours_approval",
        { approval_id: "ap-1", decision: "approved", note: "fine" },
      ],
    ]);
  });

  it("sends only the entries and lists approvals by status", async () => {
    const fake = fakeTransport({
      request_hours_approval: PENDING,
      decide_hours_approval: PENDING,
      list_hours_approvals: [PENDING, APPROVAL],
    });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const pending = await time.requestHoursApproval({ entryIds: [] }).orThrow();
    await time
      .decideHoursApproval({ approvalId: "ap-2", decision: "rejected" })
      .orThrow();
    const all = await time.hoursApprovals().orThrow();

    const open = await time
      .hoursApprovals({ status: "pending", pageSize: 5 })
      .orThrow();

    expect(pending).toEqual({
      id: "ap-2",
      organizationId: "org-1",
      status: "pending",
      requestedAt: Temporal.Instant.from(AT),
      entryIds: [],
      seconds: 0,
    });
    expect(all.map((a) => a.id)).toEqual(["ap-2", "ap-1"]);
    expect(open).toHaveLength(2);
    expect(fake.calls).toEqual([
      ["request_hours_approval", { tenant: "org-1", attrs: { entryIds: [] } }],
      [
        "decide_hours_approval",
        { approval_id: "ap-2", decision: "rejected", note: null },
      ],
      [
        "list_hours_approvals",
        { tenant: "org-1", status: null, page_size: null },
      ],
      [
        "list_hours_approvals",
        { tenant: "org-1", status: "pending", page_size: 5 },
      ],
    ]);
  });

  it("fails on an approval without an entry list", async () => {
    const fake = fakeTransport({
      decide_hours_approval: { ...APPROVAL, entryIds: "e1" },
    });

    const time = createBillableTime({
      transport: fake.transport,
      tenant: "org-1",
    });

    const result = await time.decideHoursApproval({
      approvalId: "ap-1",
      decision: "approved",
    });

    expect(result.ok).toBe(false);
  });
});
