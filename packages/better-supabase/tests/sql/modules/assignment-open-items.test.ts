import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";
import { entryOf } from "../../fixtures/block-entry.ts";

type Layout = Parameters<typeof renderBlocks>[1];

const sqlOf = (
  modules: readonly string[],
  layout: Layout = {},
  module = "assignment",
): string =>
  renderBlocks(modules, layout)
    .filter((file) => file.module === module)
    .map((file) => file.contents)
    .join("\n");

const SUBJECTS = {
  ticket: { table: "tickets", tenant: "org_id" },
  lead: { table: "leads", tenant: false as const },
  task: { table: "work_items", tenant: "org_id" },
};

const render = (on: unknown, modules = ["assignment"]): string =>
  sqlOf(modules, {
    modules: { assignment: entryOf({ on }) },
    subjects: SUBJECTS,
  });

describe("assignment open-item bindings", () => {
  it("counts the open items of a bound type per owner", () => {
    const sql = render({
      ticket: { owner: "agent_id", status: "state", closed: ["done", "lost"] },
    });

    expect(sql).toContain(`when 'ticket' then (select count(*) from`);
    expect(sql).toContain(
      `s."org_id"::text = assignment_open_load.tenant::text`,
    );
    expect(sql).toContain(
      `s."agent_id"::text = assignment_open_load.member::text`,
    );
    expect(sql).toContain(`<> all (array['done', 'lost'])`);
  });

  it("counts every item when no status or closed values are given", () => {
    const withoutStatus = render({ ticket: { owner: "agent_id" } });
    const noClosed = render({ ticket: { owner: "agent_id", status: "state" } });

    for (const sql of [withoutStatus, noClosed]) {
      expect(sql).toContain(`when 'ticket' then`);
      expect(sql).not.toContain("<> all (array[");
    }
  });

  it("counts the tasks block's assignees unless a binding names its type", () => {
    const tasks = ["tasks", "assignment"];
    const own = render({ ticket: { owner: "agent_id" } }, tasks);

    expect(own).toContain(`when 'task' then (select count(*)`);
    expect(own).toContain(`('completed', 'canceled')`);

    const bound = render(
      { ticket: { owner: "agent_id" }, task: { owner: "agent_id" } },
      tasks,
    );

    expect(bound).not.toContain(`('completed', 'canceled')`);
    expect(bound).toContain(`when 'task' then (select count(*) from`);
  });

  it.each([
    [{ ticket: { owner: "Agent" } }, /ticket\.owner must be a column name/],
    [{ ticket: {} }, /ticket\.owner must be a column name/],
    [
      { ticket: { owner: "a", status: "State" } },
      /ticket\.status must be a column name/,
    ],
    [
      { ticket: { owner: "a", status: 1 } },
      /ticket\.status must be a column name/,
    ],
    [
      { ticket: { owner: "a", closed: "done" } },
      /ticket\.closed must be a list of statuses/,
    ],
    [
      { ticket: { owner: "a", closed: [1] } },
      /ticket\.closed must be a list of statuses/,
    ],
    [{ ticket: "agent_id" }, /ticket must be an object/],
    [{ lead: { owner: "a" } }, /register "lead" with a tenant column/],
    [{ ghost: { owner: "a" } }, /register "ghost" with a tenant column/],
  ])("rejects the binding %j", (on, message) => {
    expect(() => render(on)).toThrow(message);
  });
});

describe("assignment over a thinner app layout", () => {
  const layout = (modules: Record<string, unknown>): Layout => ({
    // SAFETY: the cases pass partial module entries on purpose.
    modules: modules as never,
    subjects: SUBJECTS,
  });

  it("counts nothing for a custom tasks block", () => {
    const sql = sqlOf(
      ["tasks", "assignment"],
      layout({ tasks: { mode: "custom" } }),
    );

    expect(sql).not.toContain(`('completed', 'canceled')`);
  });

  it.each([
    ["dailyCap", `queue ?| array['dailyCap']`],
    ["weeklyCap", `queue ?| array['weeklyCap']`],
  ])("refuses a %s the queues table has no column for", (column, check) => {
    const sql = sqlOf(
      ["assignment"],
      layout({ assignment: { columns: { queues: { [column]: null } } } }),
    );

    expect(sql).toContain(check);
    expect(sql).toContain("ASSIGNMENT_CAP_UNSUPPORTED");
  });
});
