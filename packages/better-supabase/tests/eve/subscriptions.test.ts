import { describe, expect, it } from "vitest";

import type { OutboxEvent } from "../../src/blocks/outbox/outbox.ts";
import type { EveSessionAuth } from "../../src/eve/types.ts";

import { AsyncResult } from "../../src/core/result.ts";
import { supabaseSubscriptions } from "../../src/eve/subscriptions.ts";

const auth = (tenant: string): EveSessionAuth => ({
  authenticator: "supabase",
  principalType: "user",
  principalId: "user-1",
  attributes: { tenantId: tenant },
});

const event = (
  input: Partial<OutboxEvent> & Pick<OutboxEvent, "id" | "type">,
): OutboxEvent => ({
  position: 1,
  payload: { id: "row-1" },
  source: null,
  subject: null,
  tenant: "org-1",
  key: null,
  actorId: null,
  createdAt: Temporal.Instant.from("2026-11-29T00:00:00Z"),
  schemaVersion: 1,
  correlationId: "e1",
  ...input,
});

describe("supabaseSubscriptions", () => {
  const options = {
    events: [{ type: "deal.updated", description: "A deal changed" }],
  };

  it("narrows the scope to the subscriber's tenant and denies another", async () => {
    const subs = supabaseSubscriptions({
      outbox: {
        register: () => AsyncResult.ok(0),
        consume: async () => ({ delivered: 0 }),
      },
      ...options,
    });

    await expect(
      subs.definition.onSubscribe({
        auth: auth("org-1"),
        subscription: { event: "deal.updated", input: { tenant: "org-1" } },
      }),
    ).resolves.toEqual({ input: { tenant: "org-1" } });

    await expect(
      subs.definition.onSubscribe({
        auth: auth("org-1"),
        subscription: {
          event: "deal.updated",
          input: { tenant: "org-2", subject: "deal-1" },
        },
      }),
    ).rejects.toThrow("own tenant");

    await expect(
      subs.definition.onSubscribe({
        auth: null,
        subscription: { event: "deal.updated", input: { tenant: "org-1" } },
      }),
    ).rejects.toThrow("needs a tenant");
  });

  it("denies a subject the authorization check refuses, and drops it on delivery", async () => {
    const subs = supabaseSubscriptions({
      outbox: {
        register: () => AsyncResult.ok(0),
        consume: async () => ({ delivered: 0 }),
      },
      ...options,
      authorization: { canRead: ({ subject }) => subject !== "secret" },
    });

    await expect(
      subs.definition.onSubscribe({
        auth: auth("org-1"),
        subscription: {
          event: "deal.updated",
          input: { tenant: "org-1", subject: "secret" },
        },
      }),
    ).rejects.toThrow("cannot read");

    await expect(
      subs.definition.onEvent({
        auth: auth("org-1"),
        event: { name: "deal.updated", id: "e1", data: {} },
        subscription: { event: "deal.updated", input: { tenant: "org-2" } },
      }),
    ).resolves.toBeNull();

    await expect(
      subs.definition.onEvent({
        auth: auth("org-1"),
        event: { name: "deal.updated", id: "e1", data: { id: "row-1" } },
        subscription: {
          event: "deal.updated",
          input: { tenant: "org-1", subject: "deal-1" },
        },
      }),
    ).resolves.toBe("deal.updated deal-1");
  });

  it("emits the tenant scope and the subject scope with the same event id", async () => {
    const calls: unknown[] = [];

    const row = event({
      id: "evt-1",
      type: "deal.updated",
      subject: "deal/row-1",
      payload: { id: "row-1", name: "Acme" },
    });

    const subs = supabaseSubscriptions({
      ...options,
      outbox: {
        register: () => AsyncResult.ok(0),
        consume: async ({ handler }) => {
          await handler([row]);

          return { delivered: 1 };
        },
      },
    });

    await subs.relaySubscriptions(async (type, input, occurrence) => {
      calls.push({ type, input, occurrence });

      return true;
    });

    const denied = supabaseSubscriptions({
      outbox: {
        register: () => AsyncResult.ok(0),
        consume: async () => ({ delivered: 0 }),
      },
      ...options,
      secret: "relay-secret",
    });

    await expect(
      denied.relayRoute.handler(
        new Request("https://eve.example/subscriptions"),
        { experimental: { subscriptions: { emit: async () => false } } },
      ),
    ).resolves.toMatchObject({ status: 401 });

    const accepted = supabaseSubscriptions({
      outbox: {
        register: () => AsyncResult.ok(0),
        consume: async ({ handler }) => {
          await handler([
            event({ id: "skip-tenant", type: "deal.updated", tenant: null }),
            event({ id: "skip-type", type: "other.updated" }),
          ]);

          return { delivered: 0 };
        },
      },
      ...options,
      secret: "relay-secret",
      format: () => "",
    });

    await expect(
      accepted.definition.onEvent({
        auth: auth("org-1"),
        event: { name: "deal.updated", id: "e1", data: { id: "row-1" } },
        subscription: { event: "deal.updated", input: { tenant: "org-1" } },
      }),
    ).resolves.toBeNull();

    await expect(
      accepted.relayRoute.handler(
        new Request("https://eve.example/subscriptions", {
          headers: { authorization: "Bearer relay-secret" },
        }),
        { experimental: { subscriptions: { emit: async () => false } } },
      ),
    ).resolves.toMatchObject({ status: 204 });

    expect(calls).toEqual([
      {
        type: "deal.updated",
        input: { tenant: "org-1" },
        occurrence: { id: "evt-1", data: { id: "row-1", name: "Acme" } },
      },
      {
        type: "deal.updated",
        input: { tenant: "org-1", subject: "deal/row-1" },
        occurrence: { id: "evt-1", data: { id: "row-1", name: "Acme" } },
      },
    ]);
  });

  it("suppresses delivery when the formatter returns null instead of falling back to the default message", async () => {
    const subs = supabaseSubscriptions({
      outbox: {
        register: () => AsyncResult.ok(0),
        consume: async () => ({ delivered: 0 }),
      },
      ...options,
      format: ({ data }) =>
        data["important"] === true ? `Important: ${String(data["id"])}` : null,
    });

    await expect(
      subs.definition.onEvent({
        auth: auth("org-1"),
        event: { name: "deal.updated", id: "e1", data: { id: "row-1" } },
        subscription: {
          event: "deal.updated",
          input: { tenant: "org-1", subject: "deal-1" },
        },
      }),
    ).resolves.toBeNull();

    await expect(
      subs.definition.onEvent({
        auth: auth("org-1"),
        event: {
          name: "deal.updated",
          id: "e2",
          data: { id: "row-2", important: true },
        },
        subscription: {
          event: "deal.updated",
          input: { tenant: "org-1", subject: "deal-2" },
        },
      }),
    ).resolves.toBe("Important: row-2");
  });

  it("drops messages when authorization is revoked after subscribing or tenant/auth mismatches", async () => {
    let allowed = true;
    const checks: unknown[] = [];

    const subs = supabaseSubscriptions({
      outbox: {
        register: () => AsyncResult.ok(0),
        consume: async () => ({ delivered: 0 }),
      },
      ...options,
      authorization: {
        canRead: (input) => {
          checks.push(input);

          return allowed;
        },
      },
    });

    await expect(
      subs.definition.onSubscribe({
        auth: auth("org-1"),
        subscription: {
          event: "deal.updated",
          input: { tenant: "org-1", subject: "deal-1" },
        },
      }),
    ).resolves.toEqual({ input: { tenant: "org-1", subject: "deal-1" } });

    await expect(
      subs.definition.onEvent({
        auth: auth("org-1"),
        event: { name: "deal.updated", id: "e1", data: { id: "row-1" } },
        subscription: {
          event: "deal.updated",
          input: { tenant: "org-1", subject: "deal-1" },
        },
      }),
    ).resolves.toBe("deal.updated deal-1");

    // Revoke read access after subscribing; subsequent deliveries must drop.
    allowed = false;

    await expect(
      subs.definition.onEvent({
        auth: auth("org-1"),
        event: { name: "deal.updated", id: "e2", data: { id: "row-1" } },
        subscription: {
          event: "deal.updated",
          input: { tenant: "org-1", subject: "deal-1" },
        },
      }),
    ).resolves.toBeNull();

    // Missing auth or tenant mismatch drops delivery without invoking canRead.
    await expect(
      subs.definition.onEvent({
        auth: null,
        event: { name: "deal.updated", id: "e3", data: { id: "row-1" } },
        subscription: {
          event: "deal.updated",
          input: { tenant: "org-1", subject: "deal-1" },
        },
      }),
    ).resolves.toBeNull();

    await expect(
      subs.definition.onEvent({
        auth: auth("org-2"),
        event: { name: "deal.updated", id: "e4", data: { id: "row-1" } },
        subscription: {
          event: "deal.updated",
          input: { tenant: "org-1", subject: "deal-1" },
        },
      }),
    ).resolves.toBeNull();

    expect(checks).toEqual([
      {
        principalId: "user-1",
        tenant: "org-1",
        table: "deal",
        subject: "deal-1",
      },
      {
        principalId: "user-1",
        tenant: "org-1",
        table: "deal",
        subject: "deal-1",
      },
      {
        principalId: "user-1",
        tenant: "org-1",
        table: "deal",
        subject: "deal-1",
      },
    ]);
  });
});
