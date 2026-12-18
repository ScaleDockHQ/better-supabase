import { describe, expect, it, vi } from "vitest";

import {
  attachActions,
  createStateMachine,
  toStateMachineError,
} from "../../../src/blocks/state-machine/state-machine.ts";
import { createSubjects } from "../../../src/blocks/subjects/subjects.ts";
import { dbError } from "../../../src/core/errors.ts";

describe("state-machine actions and subjects overview", () => {
  it("maps every state-machine hint in toStateMachineError", () => {
    const cases: readonly [string | undefined, string][] = [
      ["STATE_TRANSITION_INVALID", "invalid_transition"],
      ["STATE_ACTION_UNKNOWN", "invalid_transition"],
      ["STATE_MACHINE_UNKNOWN", "invalid_transition"],
      ["STATE_GUARD_FAILED", "guard_failed"],
      ["STATE_ACTION_INPUT_INVALID", "guard_failed"],
      ["STATE_TRANSITION_FORBIDDEN", "forbidden"],
      ["STATE_APPROVAL_REQUIRED", "approval_required"],
      ["STATE_LOCKED", "locked"],
      ["STATE_PAUSED", "paused"],
      ["STALE_WRITE", "stale_write"],
      ["STATE_STATUS_UNEXPECTED", "stale_write"],
      ["STATE_SUBJECT_NOT_FOUND", "not_found"],
      ["UNRELATED", "other"],
      [undefined, "other"],
    ];

    for (const [hint, expected] of cases) {
      const error = dbError("conflict", "msg", hint ? { hint } : {});

      expect(toStateMachineError(error).tag).toBe(expected);
    }
  });

  it("covers states(), run(), actionOf() branches, and attachActions()", async () => {
    const stateRow = {
      organizationId: "org-1",
      subjectType: "order",
      subjectId: "ord-1",
      status: "draft",
      next: ["submitted"],
      actions: [
        {
          name: "submit",
          to: "submitted",
          available: true,
          blocked: null,
          requiresApproval: true,
          risk: "high",
        },
        {
          name: "decide",
          to: ["approved", "rejected"],
          available: false,
          blocked: { code: "GUARD", message: "blocked" },
          requiresApproval: false,
          risk: "medium",
        },
        {
          name: "noop",
          to: "draft",
          available: false,
          blocked: "not-an-object",
          requiresApproval: false,
          risk: "low",
        },
        {
          name: "other",
          to: "draft",
          available: false,
          blocked: null,
          requiresApproval: false,
          risk: "unknown",
        },
      ],
      order: ["draft", "submitted"],
      step: 1,
      steps: 2,
      flags: [],
      paused: false,
      version: "2026-01-01T00:00:00Z",
    };

    const call = vi
      .fn()
      .mockResolvedValueOnce({ "ord-1": stateRow })
      .mockResolvedValueOnce({
        action: "submit",
        from: "draft",
        to: "submitted",
        version: "2026-01-01T00:00:01Z",
        result: { ok: true },
      })
      .mockResolvedValueOnce({
        action: "submit",
        from: "draft",
        to: "submitted",
        version: "2026-01-01T00:00:02Z",
        result: "non-object",
      })
      .mockResolvedValueOnce({ "ord-1": stateRow })
      .mockRejectedValueOnce(dbError("not_found", "boom"));

    const machine = createStateMachine({ transport: { call } });

    const states = await machine.states({
      subjectType: "order",
      subjectIds: ["ord-1"],
    });

    expect(states.ok).toBe(true);
    expect(states.data?.["ord-1"]?.actions).toHaveLength(4);

    const run1 = await machine.run({
      subject: { type: "order", id: "ord-1" },
      action: "submit",
      input: { note: "go" },
      idempotencyKey: "k1",
      expectedVersion: Temporal.Instant.from("2026-01-01T00:00:00Z"),
      expectedStatus: "draft",
      reason: "ready",
    });

    expect(run1).toMatchObject({ ok: true, data: { result: { ok: true } } });

    const run2 = await machine.run({
      subject: { type: "order", id: "ord-1" },
      action: "submit",
    });

    expect(run2).toMatchObject({ ok: true, data: { result: {} } });

    expect(
      await attachActions([], {
        machine,
        subjectType: "order",
        id: (r: { id: string }) => r.id,
      }),
    ).toEqual([]);

    const attached = await attachActions([{ id: "ord-1" }, { id: "ord-2" }], {
      machine,
      subjectType: "order",
      id: (r) => r.id,
    });

    expect(attached[0]?.actions).toHaveLength(4);
    expect(attached[1]?.actions).toEqual([]);

    const attachedErr = await attachActions([{ id: "ord-1" }], {
      machine,
      subjectType: "order",
      id: (r) => r.id,
    });

    expect(attachedErr[0]?.actions).toEqual([]);
  });

  it("covers subjects.overview() with null, minimal, and full payloads", async () => {
    const call = vi
      .fn()
      .mockResolvedValueOnce(null)
      .mockResolvedValueOnce({
        title: "Order 1",
        url: "/orders/1",
        state: { status: "open" },
        actions: [{ name: "close" }],
        timeline: [{ id: "e1" }],
        links: [{ type: "invoice", id: "inv-1" }],
        counts: { comments: 2 },
        hidden: ["cost", 123],
      })
      .mockResolvedValueOnce({
        title: 123,
        url: null,
        actions: "bad",
        timeline: null,
        links: 42,
        counts: null,
        hidden: "bad",
      });

    const subjects = createSubjects({ transport: { call } });

    const empty = await subjects.overview({
      subject: { type: "order", id: "1" },
    });

    expect(empty).toMatchObject({ ok: true, data: { state: null, links: [] } });

    const full = await subjects.overview({
      subject: { type: "order", id: "1" },
      sections: ["state", "timeline"],
      before: Temporal.Instant.from("2026-01-01T00:00:00Z"),
      beforeId: "e0",
      pageSize: 20,
    });

    expect(full).toMatchObject({
      ok: true,
      data: {
        title: "Order 1",
        url: "/orders/1",
        counts: { comments: 2 },
        hidden: ["cost"],
      },
    });

    const minimal = await subjects.overview({
      subject: { type: "order", id: "1" },
    });

    expect(minimal).toMatchObject({
      ok: true,
      data: { state: null, actions: [], counts: {}, hidden: [] },
    });
  });
});
