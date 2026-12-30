import { describe, expect, it, vi } from "vitest";

import type { StarterWorkflow } from "../../../src/blocks/workflow-editor/starters.ts";
import type { BlockTransport } from "../../../src/core/block-transport.ts";

import { validateGraph } from "../../../src/blocks/workflow-editor/graph-validate.ts";
import {
  DEFAULT_STARTER_WORKFLOWS,
  starterGraph,
  starterList,
} from "../../../src/blocks/workflow-editor/starters.ts";
import { createWorkflowEditor } from "../../../src/blocks/workflow-editor/workflow-editor.ts";

const AT = "2026-01-01T00:00:00Z";

const DEFINITION = {
  id: "d1",
  tenant: "t1",
  slug: "quote-follow-up",
  name: "Follow up on a sent quote",
  description: null,
  createdBy: "u1",
  createdAt: AT,
  updatedAt: AT,
};

const trigger = (id: string, config: Record<string, unknown>) => ({
  id,
  definition: "d1",
  kind: "event",
  config,
  enabled: false,
  createdAt: AT,
  updatedAt: AT,
});

type Reply = (args: Readonly<Record<string, unknown>>) => unknown;

function fake(replies: Record<string, Reply>) {
  const calls: { fn: string; args: Readonly<Record<string, unknown>> }[] = [];

  const transport: BlockTransport = {
    call: vi.fn(async (_schema, fn, args) => {
      calls.push({ fn, args });
      const reply = replies[fn];

      if (reply === undefined) {
        throw new Error(`unexpected ${fn}`);
      }

      return reply(args);
    }),
  };

  return { transport, calls };
}

const draftReply: Reply = (args) => ({
  id: "v1",
  definition: "d1",
  version: 1,
  status: "draft",
  createdBy: "u1",
  createdAt: AT,
  publishedAt: null,
  graph: args["graph"],
  compiled: null,
});

const OWN: StarterWorkflow = {
  key: "renewal-call",
  title: "Call before renewal",
  description: "Creates a task to call the customer before a renewal.",
  category: "customers",
  graph: {
    nodes: [
      { id: "start", kind: "trigger" },
      { id: "call", kind: "step", step: "task.create" },
    ],
    edges: [{ id: "e1", source: "start", target: "call" }],
  },
};

describe("starter workflows", () => {
  it("ships valid default graphs once their parameters are filled", () => {
    expect(DEFAULT_STARTER_WORKFLOWS.map((starter) => starter.key)).toEqual([
      "quote-follow-up",
      "unpaid-invoice-reminder",
      "welcome-customer",
      "new-lead-owner",
    ]);

    for (const starter of DEFAULT_STARTER_WORKFLOWS) {
      const params = new Map(
        (starter.parameters ?? []).map((p) => [p.key, p.default]),
      );

      expect(validateGraph(starterGraph(starter, params))).toEqual([]);
    }
  });

  it("adds the app's starters and lets one replace a default", () => {
    const replaced = { ...OWN, key: "welcome-customer" };

    expect(starterList([OWN, replaced]).map((s) => s.key)).toEqual([
      "quote-follow-up",
      "unpaid-invoice-reminder",
      "welcome-customer",
      "new-lead-owner",
      "renewal-call",
    ]);
    expect(starterList([replaced])[2]).toBe(replaced);
    expect(starterList([OWN], false)).toEqual([OWN]);
    expect(() => starterList([{ ...OWN, key: "Bad Key" }])).toThrow(
      /lowercase letters/,
    );
  });

  it("lists by category", async () => {
    const { transport } = fake({});
    const builder = createWorkflowEditor({ transport, starters: [OWN] });

    const sales = await builder.starters.list({ category: "sales" }).orThrow();

    expect(sales.map((starter) => starter.key)).toEqual([
      "quote-follow-up",
      "new-lead-owner",
    ]);
    expect(await builder.starters.list().orThrow()).toHaveLength(5);
  });

  it("creates a draft with filled parameters, mapped steps and disabled triggers", async () => {
    const { transport, calls } = fake({
      upsert_workflow_definition: () => DEFINITION,
      upsert_workflow_draft: draftReply,
      workflow_triggers_list: () => [],
      upsert_workflow_trigger: () => trigger("tr1", { event: "quote.sent" }),
    });

    const upsertAfter = vi.fn();

    const builder = createWorkflowEditor({
      transport,
      hooks: { definitions: { upsert: { after: upsertAfter } } },
    });

    const created = await builder.starters
      .create({
        starter: "quote-follow-up",
        tenant: "t1",
        params: { days: 5 },
        steps: { "email.send": "mail.sendTemplate" },
      })
      .orThrow();

    expect(calls.map((call) => call.fn)).toEqual([
      "upsert_workflow_definition",
      "upsert_workflow_draft",
      "workflow_triggers_list",
      "upsert_workflow_trigger",
    ]);
    expect(calls[0]?.args).toMatchObject({
      tenant: "t1",
      slug: "quote-follow-up",
      name: "Follow up on a sent quote",
      subject_types: ["quote"],
    });
    expect(calls[3]?.args).toMatchObject({
      definition: "d1",
      kind: "event",
      config: { event: "quote.sent" },
      enabled: false,
    });

    const nodes = created.version.graph?.nodes ?? [];

    expect(nodes.find((node) => node.id === "wait")?.config).toEqual({
      duration: "5d",
    });
    expect(nodes.find((node) => node.id === "remind")?.step).toBe(
      "mail.sendTemplate",
    );
    expect(created.triggers.map((row) => row.id)).toEqual(["tr1"]);
    expect(upsertAfter).toHaveBeenCalledOnce();
  });

  it("keeps a trigger it created before", async () => {
    const { transport, calls } = fake({
      upsert_workflow_definition: () => DEFINITION,
      upsert_workflow_draft: draftReply,
      workflow_triggers_list: () => [
        trigger("tr9", { event: "person.created" }),
      ],
    });

    const builder = createWorkflowEditor({ transport });

    const created = await builder.starters
      .create({ starter: "welcome-customer", tenant: "t1" })
      .orThrow();

    expect(calls.map((call) => call.fn)).not.toContain(
      "upsert_workflow_trigger",
    );
    expect(created.triggers.map((row) => row.id)).toEqual(["tr9"]);
  });

  it("refuses an unknown starter, parameter or value without a call", async () => {
    const { transport, calls } = fake({});
    const builder = createWorkflowEditor({ transport });

    const missing = await builder.starters.create({ starter: "nope" });

    const unknown = await builder.starters.create({
      starter: "quote-follow-up",
      params: { hours: 2 },
    });

    const range = await builder.starters.create({
      starter: "quote-follow-up",
      params: { days: 365 },
    });

    expect(missing.ok ? undefined : missing.error.kind).toBe("not_found");
    expect(unknown.ok ? undefined : unknown.error.message).toMatch(/hours/);
    expect(range.ok ? undefined : range.error.kind).toBe("invalid_input");
    expect(calls).toEqual([]);
  });

  it("refuses a starter whose graph does not validate", async () => {
    const { transport } = fake({});

    const builder = createWorkflowEditor({
      transport,
      starters: [{ ...OWN, graph: { nodes: [], edges: [] } }],
    });

    const result = await builder.starters.create({ starter: OWN.key });

    expect(result.ok ? undefined : result.error.hint).toBe(
      "WORKFLOW_STARTER_INVALID",
    );
  });
});
