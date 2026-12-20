import { describe, expect, it, vi } from "vitest";

import type { CloudEvent } from "../../src/events/index.ts";

import { emitBlockEvent } from "../../src/core/block-events.ts";
import { EventHub } from "../../src/core/events.ts";
import { forwardBlockEvents, blockCloudEvent } from "../../src/events/index.ts";

const fixed = { id: () => "evt-1", source: "/crm" };

const time = Temporal.Instant.from("2026-01-01T00:00:00Z");

describe("block CloudEvents", () => {
  it("maps a block event to a CloudEvent", () => {
    expect(
      blockCloudEvent(
        {
          id: "own-1",
          type: "invitation.accepted",
          data: { invitationId: "i1", organizationId: "o1" },
          subject: "invitations/i1",
          tenant: "o1",
          actorId: "u1",
          time,
        },
        fixed,
      ),
    ).toEqual({
      specversion: "1.0",
      id: "evt-1",
      source: "/crm",
      type: "dev.better-supabase.invitation.accepted",
      subject: "invitations/i1",
      time: "2026-01-01T00:00:00Z",
      datacontenttype: "application/json",
      data: { invitationId: "i1", organizationId: "o1", actorId: "u1" },
      partitionkey: "o1",
      correlationid: "evt-1",
    });

    const plain = blockCloudEvent(
      {
        id: "own-1",
        type: "organization.created",
        data: { organizationId: "o1" },
        time,
      },
      { source: "/crm", typePrefix: "com.acme", now: () => time },
    );

    expect(plain.type).toBe("com.acme.organization.created");
    expect(plain).not.toHaveProperty("subject");
    expect(plain).not.toHaveProperty("partitionkey");
    expect(plain).not.toHaveProperty("causationid");
    expect(plain).toMatchObject({ id: "own-1", correlationid: "own-1" });
  });

  it("names the event that caused the work and its chain", async () => {
    const events = new EventHub();
    const sent: CloudEvent[] = [];

    const stop = forwardBlockEvents(
      { events },
      { send: (batch) => void sent.push(...batch) },
      { source: "/crm" },
    );

    const cause = { causationId: "e1", correlationId: "c1" };

    emitBlockEvent(events, "a.one", {}, { context: { cause } });
    emitBlockEvent(events, "a.two", {}, { causationId: "e2" });
    emitBlockEvent(events, "a.three", {});

    await vi.waitFor(() => {
      expect(sent).toHaveLength(3);
    });
    stop();

    expect(sent[0]).toMatchObject({ causationid: "e1", correlationid: "c1" });
    expect(sent[1]).toMatchObject({ causationid: "e2", correlationid: "e2" });
    expect(sent[2]?.["correlationid"]).toBe(sent[2]?.id);
    expect(new Set(sent.map((event) => event.id)).size).toBe(3);
  });

  it("sets dataschema per event type", () => {
    const event = blockCloudEvent(
      {
        id: "own-1",
        type: "organization.created",
        data: { organizationId: "o1" },
        time,
      },
      {
        ...fixed,
        dataschema: ({ type }) => `https://crm.test/schemas/${type}.json`,
      },
    );

    expect(event.dataschema).toBe(
      "https://crm.test/schemas/dev.better-supabase.organization.created.json",
    );
  });

  it("forwards matching block events and reports sink failures", async () => {
    const events = new EventHub();
    const sent: CloudEvent[][] = [];

    const stop = forwardBlockEvents(
      { events },
      { send: (batch) => void sent.push([...batch]) },
      { ...fixed, types: ["support_session.*", "organization.created"] },
    );

    emitBlockEvent(events, "support_session.started", {
      sessionId: "s1",
      adminId: "a1",
      targetUserId: "u1",
    });
    emitBlockEvent(events, "organization.created", { organizationId: "o1" });
    emitBlockEvent(events, "organization.switched", { organizationId: "o1" });
    stop();
    emitBlockEvent(events, "organization.created", { organizationId: "o2" });

    expect(sent.map((batch) => batch.map((event) => event.type))).toEqual([
      ["dev.better-supabase.support_session.started"],
      ["dev.better-supabase.organization.created"],
    ]);

    const onError = vi.fn();
    forwardBlockEvents(
      { events },
      { send: () => Promise.reject(new Error("down")) },
      { ...fixed, onError },
    );
    forwardBlockEvents(
      { events },
      {
        send: () => {
          throw new Error("sync");
        },
      },
      { ...fixed, onError },
    );
    emitBlockEvent(events, "webhook_endpoint.failed", { endpointId: "e1" });
    await events.settled();

    expect(onError.mock.calls.map(([error]) => String(error))).toEqual([
      "Error: sync",
      "Error: down",
    ]);
  });

  it("logs sink failures without onError", async () => {
    const error = vi.fn();

    const events = new EventHub({
      debug: vi.fn(),
      info: vi.fn(),
      warn: vi.fn(),
      error,
    });

    forwardBlockEvents(
      { events },
      { send: () => Promise.reject(new Error("down")) },
      fixed,
    );
    emitBlockEvent(events, "organization.created", { organizationId: "o1" });
    await events.settled();

    expect(error).toHaveBeenCalledWith("event sink failed", {
      cause: expect.any(Error),
    });
  });
});

describe("the acting member of an impersonated call (ADR 0921)", () => {
  it("fills impersonatedBy from the request context and sends it as data", () => {
    const hub = new EventHub();
    const seen: CloudEvent[] = [];

    forwardBlockEvents(
      { events: hub },
      { send: (events) => void seen.push(...events) },
      fixed,
    );

    emitBlockEvent(
      hub,
      "task.created",
      { id: "t1" },
      {
        actorId: "target",
        context: {
          actor: { id: "target", kind: "user", impersonator: "admin" },
        },
      },
    );

    emitBlockEvent(hub, "task.created", { id: "t2" }, { actorId: "target" });

    expect(seen[0]?.data).toEqual({
      id: "t1",
      actorId: "target",
      impersonatedBy: "admin",
    });
    expect(seen[1]?.data).toEqual({ id: "t2", actorId: "target" });
  });
});
