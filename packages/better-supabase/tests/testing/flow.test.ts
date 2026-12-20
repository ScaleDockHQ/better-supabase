import { describe, expect, it } from "vitest";

import type { DocumentTrace } from "../../src/blocks/document-links/index.ts";
import type { OutboxEvent } from "../../src/blocks/outbox/index.ts";
import type { Action } from "../../src/core/automation.ts";
import type { BetterPostgres } from "../../src/postgres/pool.ts";
import type { Flow, FlowConnection } from "../../src/testing/flow.ts";

import { defineAction } from "../../src/core/automation.ts";
import { dbError } from "../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../src/core/result.ts";
import { testFlow } from "../../src/testing/flow.ts";

const TENANT = "org-1";

const event = (
  position: number,
  type: string,
  tenant: string | null = TENANT,
): OutboxEvent => ({
  position,
  id: `e${String(position)}`,
  type,
  payload: { id: `r${String(position)}` },
  source: "test",
  subject: null,
  tenant,
  key: null,
  actorId: null,
  createdAt: Temporal.Instant.from("2026-12-16T10:00:00Z"),
  schemaVersion: 1,
  correlationId: `e${String(position)}`,
});

const RULE = {
  id: "rule-1",
  organizationId: TENANT,
  name: "Follow up",
  subjectType: null,
  trigger: "a.done",
  conditions: { id: "root", type: "group", combinator: "and", rules: [] },
  actions: [{ kind: "test.follow" }],
  enabled: true,
  version: 1,
  rank: "a",
  createdAt: "2026-12-16T10:00:00Z",
  updatedAt: "2026-12-16T10:00:00Z",
};

/**
 * A database of one events list: it answers the functions `testFlow` calls and
 * records every other statement with the role it ran under.
 */
function fakeDatabase(events: OutboxEvent[]) {
  const statements: { readonly role: string; readonly text: string }[] = [];
  const control: string[] = [];
  let role = "postgres";
  let committed = false;

  const client = {
    queryRaw: (text: string, params: unknown[] = []): Promise<unknown[]> => {
      if (text.startsWith("select set_config('request.jwt.claims'")) {
        role = String(params[1]);

        return Promise.resolve([]);
      }

      if (/^(?:savepoint|release|rollback to|set constraints)/.test(text)) {
        control.push(text);

        return Promise.resolve([]);
      }

      statements.push({ role, text });

      if (text === "boom") {
        return Promise.reject(new Error("refused"));
      }

      const trigger = params[2];

      return Promise.resolve(
        text.includes("run_rules")
          ? [
              {
                value:
                  trigger === RULE.trigger ? [{ rule: RULE, results: {} }] : [],
              },
            ]
          : [{ value: null }],
      );
    },
  };

  // SAFETY: testFlow only calls `transaction`.
  const postgres = {
    transaction: async (fn: (client: unknown) => Promise<unknown>) => {
      const made = await fn(client);
      committed = true;

      return made;
    },
  } as unknown as BetterPostgres;

  const blocks = ({ sql }: FlowConnection) => ({
    sql,
    outbox: {
      register: () => AsyncResult.ok(0),
      history: ({
        cursor = 0,
        limit = 100,
      }: { cursor?: number; limit?: number } = {}) =>
        AsyncResult.ok(
          events.filter((each) => each.position > cursor).slice(0, limit),
        ),
    },
  });

  return {
    postgres,
    blocks,
    statements,
    control,
    isCommitted: () => committed,
  };
}

const USERS = { seller: { sub: "u1" } };

const follow = (run: Action["run"]): Action =>
  defineAction({ kind: "test.follow", title: "Follow", run });

describe("testFlow", () => {
  it("runs each actor under its own role and always rolls back", async () => {
    const db = fakeDatabase([]);
    const order: string[] = [];

    await testFlow(
      {
        postgres: db.postgres,
        users: USERS,
        blocks: db.blocks,
        seed: async ({ sql, tenant }) => {
          order.push(tenant);
          await sql.queryRaw("seed");
        },
      },
      async (t) => {
        order.push(t.tenant);

        expect(t.as("seller")).toBe(t.as("seller"));

        await Promise.all([
          t.as("seller").sql.queryRaw("one"),
          t.service.sql.queryRaw("two"),
          t.sql("seller").queryRaw("three"),
          t.sql().queryRaw("four"),
        ]);
      },
    );

    expect(order[0]).toBe(order[1]);
    expect(order[0]).toMatch(/^[0-9a-f-]{36}$/);
    expect(db.statements.map(({ role, text }) => `${role} ${text}`)).toEqual([
      "none seed",
      "authenticated one",
      "service_role two",
      "authenticated three",
      "none four",
      "none select set_config('role', 'none', true)",
    ]);
    expect(db.control.at(-1)).toBe("set constraints all immediate");
    expect(db.isCommitted()).toBe(false);
  });

  it("keeps the flow going after a refused statement and passes on what the test throws", async () => {
    const db = fakeDatabase([]);

    await expect(
      testFlow(
        { postgres: db.postgres, users: USERS, blocks: db.blocks },
        async (t) => {
          await expect(t.sql("seller").queryRaw("boom")).rejects.toThrow(
            "refused",
          );

          await t.sql("seller").queryRaw("after");

          throw new Error("the test failed");
        },
      ),
    ).rejects.toThrow("the test failed");

    expect(db.control).toEqual([
      "savepoint bsb_flow",
      "rollback to savepoint bsb_flow",
      "savepoint bsb_flow",
      "release savepoint bsb_flow",
    ]);
  });

  it("drains the events an action writes too, with the event as their cause", async () => {
    const events = [event(1, "a.done"), event(2, "b.done", "org-2")];
    const db = fakeDatabase(events);
    const causes: unknown[] = [];

    await testFlow(
      {
        postgres: db.postgres,
        tenant: TENANT,
        users: USERS,
        blocks: db.blocks,
        actions: (clients) => [
          follow(async ({ context }) => {
            const { sql } = clients(context.organizationId, context.cause);

            await sql.queryRaw("work");
            causes.push(context.cause);
            events.push(event(3, "c.done"));

            return ok(null);
          }),
        ],
      },
      async (t) => {
        const drained = await t.drain();

        expect(drained.events.map(({ type }) => type)).toEqual([
          "a.done",
          "c.done",
        ]);
        expect(drained.outcomes).toHaveLength(1);
        expect(await t.drain()).toEqual({ events: [], outcomes: [] });
        expect((await t.events()).map(({ type }) => type)).toEqual([
          "a.done",
          "c.done",
        ]);

        await t.expectEvents(["a.done", "c.done"]);
        await t.expectEvents([]);

        await expect(t.expectEvents(["c.done", "a.done"])).rejects.toThrow(
          "no a.done after c.done; the events were a.done, c.done",
        );
        await expect(t.expectEvents(["z.done"])).rejects.toThrow("no z.done;");
      },
    );

    expect(causes).toEqual([{ causationId: "e1", correlationId: "e1" }]);
    expect(db.statements).toContainEqual({
      role: "service_role",
      text: "work",
    });
  });

  it("fails a drain on a failed action and on automations that never stop", async () => {
    const run = async (
      events: OutboxEvent[],
      actions: () => readonly Action[],
    ) => {
      const db = fakeDatabase(events);

      await testFlow(
        {
          postgres: db.postgres,
          tenant: TENANT,
          users: USERS,
          blocks: db.blocks,
          actions,
        },
        async (t) => {
          await t.drain();
        },
      );
    };

    await expect(
      run([event(1, "a.done")], () => [
        follow(async () => err(dbError("forbidden", "not allowed"))),
      ]),
    ).rejects.toThrow("the test.follow action failed: not allowed");

    const endless = [event(1, "a.done")];

    await expect(
      run(endless, () => [
        follow(async () => {
          endless.push(event(endless.length + 1, "a.done"));

          return ok(null);
        }),
      ]),
    ).rejects.toThrow("still writing events after 25 rounds");
  });

  it("reads every page of a long history", async () => {
    const db = fakeDatabase(
      Array.from({ length: 501 }, (_, index) => event(index + 1, "b.done")),
    );

    await testFlow(
      {
        postgres: db.postgres,
        tenant: TENANT,
        users: USERS,
        blocks: db.blocks,
      },
      async (t) => {
        expect(await t.events()).toHaveLength(501);
      },
    );
  });

  it("checks the types on a document's trace", async () => {
    const db = fakeDatabase([]);
    const seen: unknown[] = [];

    const trace: DocumentTrace = {
      documents: [
        {
          type: "invoice",
          id: "i1",
          kind: "lineage",
          depth: 1,
          direction: "sources",
          via: { type: "payment", id: "p1" },
        },
      ],
      truncated: false,
    };

    const payment = { type: "payment", id: "p1" };

    await testFlow(
      {
        postgres: db.postgres,
        users: USERS,
        blocks: (connection) => ({
          ...db.blocks(connection),
          documentLinks: {
            trace: (input: unknown) => {
              seen.push(input);

              return AsyncResult.ok(trace);
            },
          },
        }),
      },
      async (t) => {
        expect(await t.trace(payment)).toBe(trace);

        await t.expectTrace(payment, ["invoice"], "targets");

        await expect(t.expectTrace(payment, ["order"])).rejects.toThrow(
          "the trace of payment p1 is invoice; expected order",
        );
        await expect(t.expectTrace(payment, [])).rejects.toThrow(
          "expected nothing",
        );
      },
    );

    expect(seen.slice(0, 2)).toEqual([
      { document: payment, direction: "sources" },
      { document: payment, direction: "targets" },
    ]);

    const bare = async (t: Flow<ReturnType<typeof db.blocks>, "seller">) => {
      await t.expectTrace(payment, []);
    };

    await expect(
      testFlow(
        { postgres: db.postgres, users: USERS, blocks: db.blocks },
        bare,
      ),
    ).rejects.toThrow("pass a documentLinks client");
  });
});
