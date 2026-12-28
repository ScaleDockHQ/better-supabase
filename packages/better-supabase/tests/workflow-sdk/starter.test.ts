import { beforeEach, describe, expect, it, vi } from "vitest";

import type { OutboxEvent } from "../../src/blocks/outbox/outbox.ts";

const start = vi.fn(
  async (_workflow: unknown, _args: unknown[], _options: unknown) => ({
    runId: "wrun_new",
  }),
);

const getRun = vi.fn((runId: string) => ({ runId }));

const listRuns = vi.fn(
  async (_params: unknown): Promise<{ data: { runId: string }[] }> => ({
    data: [],
  }),
);

const world = { analytics: { runs: { list: listRuns } } };

// SAFETY: structural stand-ins for the members the starter imports.
vi.mock(import("workflow/api"), () => ({ start, getRun }) as never);

vi.mock(
  import("workflow/runtime"),
  () => ({ getWorld: async () => world }) as never,
);

const { startOnEvent, workflowStarter } =
  await import("../../src/workflow-sdk/starter.ts");

const approve = async (_id: string): Promise<void> => undefined;

beforeEach(() => {
  start.mockClear();
  listRuns.mockClear();
  listRuns.mockResolvedValue({ data: [] });
});

function event(overrides: Partial<OutboxEvent> = {}): OutboxEvent {
  return {
    position: 1,
    id: "e1",
    type: "invoice.paid",
    payload: { invoice: "i1" },
    source: null,
    subject: null,
    tenant: "t1",
    key: null,
    actorId: "u1",
    createdAt: Temporal.Instant.from("2026-01-01T00:00:00Z"),
    schemaVersion: 1,
    correlationId: "e1",
    ...overrides,
  };
}

const publisher = { publisher: "p1", permissions: ["invoice.approve"] };

const asPublisher = {
  actor: { id: "p1", kind: "user" as const },
  tenant: "t1",
  claims: { bsb_permission_cap: ["invoice.approve"] },
};

describe("workflowStarter", () => {
  it("starts a schedule as its runAs publisher, with the creator as the trigger", async () => {
    const starter = workflowStarter(
      { approve },
      {
        runAs: publisher,
        args: (call, context) => [context, ...(call.input as unknown[])],
      },
    );

    expect(
      await starter({
        source: "schedule",
        workflow: "approve",
        input: ["i1"],
        tenant: "t1",
        actor: "u1",
        idempotencyKey: "schedule:s1:x",
      }),
    ).toBe("wrun_new");
    expect(start.mock.calls[0]?.[1]).toEqual([asPublisher, "i1"]);
    expect(start.mock.calls[0]?.[2]).toEqual({
      attributes: {
        "bsb.publisher": "p1",
        "bsb.trigger": "u1",
        "bsb.tenant": "t1",
        "bsb.actor": "u1",
        "bsb.principal_kind": "user",
        "bsb.principal": "p1",
        "bsb.key": "schedule:s1:x",
      },
    });
  });

  it("refuses a schedule without runAs, or when runAs returns null", async () => {
    const call = {
      source: "schedule" as const,
      workflow: "approve",
      input: [],
      tenant: "t1",
      actor: "u1",
      idempotencyKey: "schedule:s1:x",
    };

    await expect(workflowStarter({ approve })(call)).rejects.toThrow(
      "needs a runAs publisher",
    );
    await expect(
      workflowStarter({ approve }, { runAs: () => null })(call),
    ).rejects.toThrow("runAs refused");
    await expect(
      workflowStarter(
        { approve },
        { runAs: { publisher: "", permissions: [] } },
      )(call),
    ).rejects.toThrow("needs a publisher");
    expect(start).not.toHaveBeenCalled();
  });

  it("starts an admission request as its actor", async () => {
    const starter = workflowStarter({ approve });
    await starter({
      source: "admission",
      workflow: "approve",
      input: "single",
      tenant: "t1",
      actor: "u1",
      idempotencyKey: "admission:q1",
    });

    expect(start.mock.calls[0]?.[1]).toEqual(["single"]);
    expect(start.mock.calls[0]?.[2]).toMatchObject({
      attributes: { "bsb.actor": "u1", "bsb.key": "admission:q1" },
    });
    await expect(
      starter({
        source: "admission",
        workflow: "missing",
        input: [],
        tenant: undefined,
        actor: undefined,
        idempotencyKey: "k",
      }),
    ).rejects.toThrow('no workflow named "missing"');
  });
});

describe("startOnEvent", () => {
  it("starts matching events once each, as the runAs publisher", async () => {
    const handler = startOnEvent(approve, {
      types: ["invoice.*"],
      runAs: publisher,
    });

    await handler([
      event(),
      event({ id: "e2", type: "customer.created" }),
      event({ id: "e3", actorId: null, tenant: null, type: "invoice.voided" }),
    ]);

    expect(start).toHaveBeenCalledTimes(2);
    expect(start.mock.calls[0]?.[1]).toEqual([{ invoice: "i1" }]);
    expect(start.mock.calls[0]?.[2]).toEqual({
      attributes: {
        "bsb.publisher": "p1",
        "bsb.trigger": "u1",
        "bsb.tenant": "t1",
        "bsb.actor": "u1",
        "bsb.principal_kind": "user",
        "bsb.principal": "p1",
        "bsb.key": "event:e1",
      },
    });
    expect(start.mock.calls[1]?.[2]).toEqual({
      attributes: {
        "bsb.publisher": "p1",
        "bsb.principal_kind": "user",
        "bsb.principal": "p1",
        "bsb.key": "event:e3",
      },
    });
  });

  it("maps arguments, matches every type with * and skips a refused event", async () => {
    const handler = startOnEvent(approve, {
      types: ["*"],
      args: (entry): [string] => [entry.id],
      runAs: (entry) => (entry.id === "e1" ? publisher : null),
      world: world as never,
    });

    await handler([event({ type: "anything" }), event({ id: "e2" })]);

    expect(start).toHaveBeenCalledOnce();
    expect(start.mock.calls[0]?.[1]).toEqual(["e1"]);

    const exact = startOnEvent(approve, {
      types: ["invoice.paid"],
      runAs: publisher,
    });

    await exact([event({ type: "invoice.paidx" })]);

    expect(start).toHaveBeenCalledOnce();
  });

  it("records a ticket per event and passes the publisher's context to args", async () => {
    const seen: unknown[] = [];

    const handler = startOnEvent(approve, {
      types: ["*"],
      runAs: publisher,
      ticket: (entry) => (entry.id === "e1" ? `ticket:${entry.id}` : undefined),
      args: (entry, context): [string] => {
        seen.push(context);

        return [entry.id];
      },
    });

    await handler([event(), event({ id: "e2" })]);

    expect(seen).toEqual([
      { ...asPublisher, ticket: "ticket:e1" },
      asPublisher,
    ]);
    expect(start.mock.calls[0]?.[2]).toEqual({
      attributes: {
        "bsb.publisher": "p1",
        "bsb.trigger": "u1",
        "bsb.tenant": "t1",
        "bsb.actor": "u1",
        "bsb.principal_kind": "user",
        "bsb.principal": "p1",
        "bsb.ticket": "ticket:e1",
        "bsb.key": "event:e1",
      },
    });
  });
});
