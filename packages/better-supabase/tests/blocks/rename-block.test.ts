import { describe, expect, it } from "vitest";

import type { BlockTransport } from "../../src/core/block-transport.ts";

import { defineBlock } from "../../src/blocks/define-block.ts";
import { renameBlock } from "../../src/blocks/rename-block.ts";
import { tasksBlock } from "../../src/blocks/tasks/manifest.ts";
import { wrapTransport } from "../../src/core/block-hooks.ts";
import { blockNames } from "../../src/core/block-names.ts";

const NAMES = {
  entities: [
    {
      from: { singular: "task", plural: "tasks" },
      to: { singular: "task", plural: "tasks" },
    },
    {
      from: { singular: "project", plural: "projects" },
      to: { singular: "initiative", plural: "initiatives" },
    },
  ],
} as const;

const TASK = {
  id: "w1",
  tenant_id: "o",
  number: 1,
  identifier: "T-1",
  title: "Ship",
  initiative_id: "p1",
  priority: 0,
  progress: 0,
  pipeline_id: "pl1",
  stage_id: "s1",
  stage_entered_at: "2026-10-20T09:00:00Z",
  state: "started",
  locked: false,
  rank: "V",
  archived_at: null,
  created_by: "u1",
  created_at: "2026-10-14T09:00:00Z",
  updated_at: "2026-10-14T09:00:00Z",
  assignees: [],
};

/** A SQL side that already speaks the renamed nouns. */
function sql(): {
  readonly calls: [string, Readonly<Record<string, unknown>>][];
  readonly transport: BlockTransport;
} {
  const calls: [string, Readonly<Record<string, unknown>>][] = [];

  const results: Readonly<Record<string, unknown>> = {
    list_tasks: [TASK],
    upsert_initiative: {
      id: "p1",
      key: "PAY",
      name: "Payments",
      status: "active",
    },
    update_tasks: {
      accepted: [{ taskId: "w1", field: "initiativeId" }],
      rejected: [],
    },
  };

  const transport: BlockTransport = {
    call: async (_schema, fn, args) => {
      calls.push([fn, args]);

      return results[fn];
    },
  };

  return { calls, transport: wrapTransport(transport, blockNames(NAMES)) };
}

describe("renameBlock", () => {
  it("renames the client's methods, arguments and results", async () => {
    const { calls, transport } = sql();
    const tasks = renameBlock(tasksBlock, NAMES).create?.({ transport });

    const listed = await tasks
      ?.list({ organizationId: "o", initiativeId: "p1" })
      .orThrow();

    const saved = await tasks
      ?.saveInitiative({
        organizationId: "o",
        initiative: { key: "PAY", name: "Payments" },
      })
      .orThrow();

    const changed = await tasks
      ?.update({
        changes: [{ taskId: "w1", field: "initiativeId", value: "p2" }],
      })
      .orThrow();

    expect({
      initiative: listed?.[0]?.initiativeId,
      saved: saved?.name,
      changed,
      calls: calls.map(([fn]) => fn),
      filter: calls[0]?.[1]["filter"],
      changes: calls[2]?.[1]["changes"],
    }).toEqual({
      initiative: "p1",
      saved: "Payments",
      changed: {
        accepted: [{ taskId: "w1", field: "initiativeId" }],
        rejected: [],
      },
      calls: ["list_tasks", "upsert_initiative", "update_tasks"],
      filter: { initiativeId: "p1" },
      changes: [{ taskId: "w1", field: "initiativeId", value: "p2" }],
    });
  });

  it("renames the entity keys of the declared surface", () => {
    const tasks = renameBlock(tasksBlock, NAMES);

    expect(Object.keys(tasks.entities)).toContain("initiative");
    expect(Object.keys(tasks.entities)).not.toContain("project");
    expect(tasks.entities["initiative"]).toStrictEqual(
      tasksBlock.entities["project"],
    );
  });

  it("renames the event types and keeps the name", () => {
    const tasks = renameBlock(tasksBlock, NAMES);

    expect({ name: tasks.name, types: tasks.events.types }).toEqual({
      name: "tasks",
      types: [
        "task.created",
        "task.updated",
        "task.assigned",
        "task.closed",
        "task.reopened",
        "task.archived",
        "task.restored",
        "task.purged",
        "task.deleted",
        "task.unblocked",
        "task.blocker_added",
        "task.blocker_released",
        "task.claimed",
        "task.released",
        "task.claim_expired",
        "task.failed",
        "task.delegated",
        "task.held",
        "task.hold_released",
        "initiative.created",
        "initiative.updated",
        "initiative.archived",
        "initiative.restored",
        "initiative.deleted",
        "iteration.created",
        "iteration.updated",
        "iteration.deleted",
        "iteration.started",
        "iteration.completed",
        "initiative_milestone.created",
        "initiative_milestone.updated",
        "initiative_milestone.deleted",
      ],
    });
  });

  it("renames the event types through `events` on a renamed install", () => {
    const ticket = { singular: "ticket", plural: "tickets" } as const;

    const tickets = renameBlock(tasksBlock, {
      entities: [{ from: { singular: "task", plural: "tasks" }, to: ticket }],
      events: [{ from: { singular: "task", plural: "tasks" }, to: ticket }],
    });

    expect(tickets.events.types).toContain("ticket.created");
    expect(tickets.events.types).not.toContain("task.created");
  });

  it("runs hooks on the renamed client", async () => {
    const { transport } = sql();
    const seen: string[] = [];

    const tasks = renameBlock(tasksBlock, NAMES).create?.({
      transport,
      hooks: {
        saveInitiative: {
          before: ([{ initiative }], info) => {
            seen.push(`${info.method}:${initiative.name}`);
          },
        },
      },
    });

    await tasks?.saveInitiative({
      organizationId: "o",
      initiative: { key: "PAY", name: "Payments" },
    });

    expect(seen).toEqual(["saveInitiative:Payments"]);
  });

  it("gives the ports the client under the default names", () => {
    const block = defineBlock({
      name: "items",
      category: "work",
      create: () => ({ listTasks: () => "listed" }),
      provides: {
        sink: (client: { readonly listTasks: () => string }) => {
          client.listTasks();

          return;
        },
      },
    });

    const tasks = renameBlock(block, NAMES);
    const client = tasks.create?.({ transport: sql().transport });
    const provide = tasks.provides.sink;

    expect({
      method: client?.listTasks(),
      port: provide(client as never, {} as never),
    }).toEqual({ method: "listed", port: undefined });
  });

  it("renames the events and read methods `invalidates` lists", () => {
    const block = defineBlock({
      name: "items",
      category: "work",
      invalidates: { "task.*": ["listTasks", "getTask"] },
    });

    expect(renameBlock(block, NAMES).invalidates).toEqual({
      "task.*": ["listTasks", "getTask"],
    });
  });

  it("renames promises, callbacks and handler objects, through with and using", async () => {
    const seen: unknown[] = [];

    const block = defineBlock({
      name: "items",
      category: "work",
      create: () => ({
        kind: { taskId: "w0" },
        fetchTask: async (id: string) => ({ taskId: id }),
        onTask: (callback: (item: { taskId: string }) => unknown) =>
          callback({ taskId: "w1" }),
        watch: (handlers: {
          readonly scope: { readonly taskId: string };
          readonly onTask: (item: { taskId: string }) => void;
        }) => {
          seen.push(handlers.scope);
          handlers.onTask({ taskId: "w2" });
        },
      }),
    });

    const tasks = renameBlock(block, NAMES)
      .with({})
      .using(block.create as never);

    // SAFETY: the renamed client's keys, read without its generated type.
    const client = tasks.create?.({ transport: sql().transport }) as {
      readonly kind: unknown;
      readonly fetchTask: (id: string) => Promise<unknown>;
      readonly onTask: (callback: (item: unknown) => unknown) => unknown;
      readonly watch: (handlers: {
        readonly scope: { readonly taskId: string };
        readonly onTask: (item: unknown) => void;
      }) => void;
    };

    const callbackResult = client.onTask((item) => {
      seen.push(item);

      return { taskId: "w9" };
    });

    client.watch({
      scope: { taskId: "w3" },
      onTask: (item) => {
        seen.push(item);
      },
    });

    expect({
      kind: client.kind,
      fetched: await client.fetchTask("w4"),
      callbackResult,
      seen,
    }).toEqual({
      kind: { taskId: "w0" },
      fetched: { taskId: "w4" },
      callbackResult: { taskId: "w9" },
      seen: [{ taskId: "w1" }, { taskId: "w3" }, { taskId: "w2" }],
    });
  });

  it("returns the block itself when nothing is renamed", () => {
    expect(renameBlock(tasksBlock, undefined)).toBe(tasksBlock);
  });
});
