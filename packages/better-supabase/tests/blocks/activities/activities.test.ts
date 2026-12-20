import { describe, expect, it } from "vitest";

import { createActivities } from "../../../src/blocks/activities/index.ts";

function transport(
  results: Record<string, (args: Record<string, unknown>) => unknown>,
) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    call(_schema: string, fn: string, args: Record<string, unknown>) {
      calls.push([fn, args]);
      const result = results[fn];

      if (!result) {
        return Promise.reject(new Error(`unexpected ${fn}`));
      }

      return Promise.resolve(result(args));
    },
  };
}

const ROW = {
  id: "e1",
  tenant_id: "o",
  type: "task",
  title: "Send proposal",
  body: null,
  outcome: null,
  owner_id: "u1",
  due_at: "2026-10-16T09:00:00Z",
  done_at: null,
  duration_seconds: null,
  external_ref: null,
  created_by: "u1",
  created_at: "2026-10-14T09:00:00Z",
  updated_at: "2026-10-14T09:00:00Z",
  subjects: [{ type: "deal", id: "d1" }],
  overdue: false,
};

describe("activities block", () => {
  it("logs with instants as ISO text and reads the row", async () => {
    const t = transport({ log_activity: () => ROW });
    const due = Temporal.Instant.from("2026-10-16T09:00:00Z");

    const activity = await createActivities({ transport: t })
      .log({
        organizationId: "o",
        input: { type: "task", title: "Send proposal", dueAt: due },
        subjects: [{ type: "deal", id: "d1" }],
      })
      .orThrow();

    expect(t.calls[0]).toEqual([
      "log_activity",
      {
        tenant: "o",
        attrs: {
          type: "task",
          title: "Send proposal",
          dueAt: "2026-10-16T09:00:00Z",
        },
        subjects: [{ type: "deal", id: "d1" }],
      },
    ]);
    expect(activity).toMatchObject({
      id: "e1",
      ownerId: "u1",
      subjects: [{ type: "deal", id: "d1" }],
      overdue: false,
    });
    expect(activity.dueAt?.equals(due)).toBe(true);
    expect(activity.doneAt).toBeUndefined();
  });

  it("reads progress note fields, amends and marks errors", async () => {
    const NOTE = {
      ...ROW,
      type: "note",
      audience: "restricted",
      restricted_roles: ["nurse"],
      category: "medical",
      locked_at: "2026-10-15T09:00:00Z",
      amends_id: "e0",
      goal_id: "g1",
      marked_error_at: null,
      marked_error_by: null,
      marked_error_reason: null,
    };

    const t = transport({
      amend_activity: () => NOTE,
      mark_activity_error: () => ({
        ...NOTE,
        audience: "everyone",
        marked_error_at: "2026-10-14T10:00:00Z",
        marked_error_by: "u1",
        marked_error_reason: "Wrong client",
      }),
    });

    const activities = createActivities({ transport: t });

    const addendum = await activities
      .amend({ id: "e0", body: "Also ate well" })
      .orThrow();

    expect(addendum).toMatchObject({
      audience: "restricted",
      restrictedRoles: ["nurse"],
      category: "medical",
      amendsId: "e0",
      goalId: "g1",
    });
    expect(addendum.lockedAt?.toString()).toBe("2026-10-15T09:00:00Z");
    expect(addendum.markedErrorAt).toBeUndefined();

    const flagged = await activities
      .markError({ id: "e1", reason: "Wrong client" })
      .orThrow();

    expect(flagged).toMatchObject({
      markedErrorBy: "u1",
      markedErrorReason: "Wrong client",
    });
    expect(flagged.audience).toBeUndefined();
    expect(flagged.markedErrorAt).toBeDefined();
    expect(t.calls).toEqual([
      ["amend_activity", { activity: "e0", body: "Also ate well" }],
      ["mark_activity_error", { activity: "e1", reason: "Wrong client" }],
    ]);
  });

  it("clears with null and keeps records unless given", async () => {
    const t = transport({ update_activity: () => ROW });
    await createActivities({ transport: t })
      .update({ id: "e1", input: { dueAt: null, body: null } })
      .orThrow();

    expect(t.calls[0]?.[1]).toEqual({
      activity: "e1",
      attrs: { body: null, dueAt: null },
      subjects: null,
    });
  });

  it("completes, removes and reads lists", async () => {
    const t = transport({
      complete_activity: () => ({ ...ROW, done_at: "2026-10-14T10:00:00Z" }),
      archive_activity: () => ROW,
      restore_activity: () => ROW,
      purge_activity: () => true,
      activities_of: () => [ROW],
      next_activity: () => null,
      open_activities: () => [ROW],
    });

    const activities = createActivities({ transport: t });

    expect(
      (await activities.complete({ id: "e1", outcome: "sent" }).orThrow())
        .doneAt,
    ).toBeDefined();

    await activities.archive("e1").orThrow();
    await activities.restore("e1").orThrow();

    expect(await activities.purge("e1").orThrow()).toBe(true);
    expect(
      await activities
        .of({ subject: { type: "deal", id: "d1" }, types: ["call"], limit: 10 })
        .orThrow(),
    ).toHaveLength(1);
    expect(
      await activities.next({ type: "deal", id: "d1" }).orThrow(),
    ).toBeUndefined();
    expect(
      await activities.open({ organizationId: "o" }).orThrow(),
    ).toHaveLength(1);
    expect(t.calls.map(([fn, args]) => [fn, args])).toEqual([
      ["complete_activity", { activity: "e1", done: true, outcome: "sent" }],
      ["archive_activity", { activity: "e1" }],
      ["restore_activity", { activity: "e1" }],
      ["purge_activity", { activity: "e1" }],
      [
        "activities_of",
        {
          subject_type: "deal",
          subject_id: "d1",
          types: ["call"],
          before: null,
          before_id: null,
          page_size: 10,
          archived: false,
        },
      ],
      ["next_activity", { subject_type: "deal", subject_id: "d1" }],
      [
        "open_activities",
        { tenant: "o", owner: null, due_before: null, page_size: null },
      ],
    ]);
  });
});

describe("activities block, optional fields", () => {
  it("reads every optional field and reopens with done false", async () => {
    const full = {
      ...ROW,
      body: "Notes",
      outcome: "connected",
      done_at: "2026-10-14T10:00:00Z",
      duration_seconds: 900,
      external_ref: "msg-1",
      overdue: true,
    };

    const t = transport({
      complete_activity: () => full,
      next_activity: () => full,
    });

    const logged: unknown[] = [];

    const activities = createActivities({
      transport: t,
      logger: {
        error: (...args: unknown[]) => void logged.push(args),
        warn: () => undefined,
        info: () => undefined,
        debug: () => undefined,
      },
      hooks: { next: { after: () => undefined } },
    });

    const done = await activities.complete({ id: "e1", done: false }).orThrow();

    expect(done).toMatchObject({
      body: "Notes",
      outcome: "connected",
      durationSeconds: 900,
      externalRef: "msg-1",
      overdue: true,
    });
    expect(
      (await activities.next({ type: "deal", id: "d1" }).orThrow())?.id,
    ).toBe("e1");
    expect(t.calls[0]?.[1]).toEqual({
      activity: "e1",
      done: false,
      outcome: null,
    });
  });

  it("passes list windows and owners", async () => {
    const t = transport({
      activities_of: () => [],
      open_activities: () => [],
      update_activity: () => ROW,
    });

    const activities = createActivities({ transport: t });
    const at = Temporal.Instant.from("2026-10-14T00:00:00Z");
    await activities
      .of({ subject: { type: "deal", id: "d1" }, before: at })
      .orThrow();
    await activities
      .open({ organizationId: "o", ownerId: "u2", dueBefore: at, limit: 5 })
      .orThrow();
    await activities
      .update({
        id: "e1",
        input: { doneAt: at },
        subjects: [{ type: "deal", id: "d1" }],
      })
      .orThrow();

    expect(t.calls.map(([, args]) => args)).toEqual([
      {
        subject_type: "deal",
        subject_id: "d1",
        types: null,
        before: "2026-10-14T00:00:00Z",
        before_id: null,
        page_size: null,
        archived: false,
      },
      {
        tenant: "o",
        owner: "u2",
        due_before: "2026-10-14T00:00:00Z",
        page_size: 5,
      },
      {
        activity: "e1",
        attrs: { doneAt: "2026-10-14T00:00:00Z" },
        subjects: [{ type: "deal", id: "d1" }],
      },
    ]);
  });
});
