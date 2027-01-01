import { describe, expect, it } from "vitest";

import type { PlanIdLike } from "../../src/create/access-widening.ts";
import type { PlanLike } from "../../src/create/plan-gate.ts";

import { gatePlan, parseRenameHints } from "../../src/create/plan-gate.ts";

const plan: PlanLike = {
  actions: [
    {
      sql: "alter table public.a add column x int",
      verb: "alter",
      dataLoss: "none",
    },
    { sql: "drop table public.old", verb: "drop", dataLoss: "destructive" },
  ],
  deltas: [],
  renameCandidates: [
    {
      kind: "table",
      from: "table:public.old",
      to: "table:public.new",
      status: "unambiguous",
    },
    {
      kind: "table",
      from: "table:public.p",
      to: "table:public.q",
      status: "unambiguous",
    },
    {
      kind: "table",
      from: "table:public.m",
      to: "table:public.n",
      status: "ambiguous",
    },
  ],
};

describe("parseRenameHints", () => {
  it("reads rename lines", () => {
    expect(
      parseRenameHints(
        "-- bsb: rename old -> new\nselect 1;\n-- bsb: rename public.p->q",
      ),
    ).toEqual([
      { from: "old", to: "new" },
      { from: "public.p", to: "q" },
    ]);
  });
});

describe("gatePlan", () => {
  it("blocks data loss and asks about unconfirmed renames", () => {
    const gate = gatePlan(plan);

    expect(gate.blocked).toBe(true);
    expect(gate.accepted).toEqual([]);
    expect(gate.questions).toHaveLength(2);
    expect(gate.unresolved).toHaveLength(1);
    expect(gate.issues.map((issue) => issue.code)).toEqual([
      "plan_rename_question",
      "plan_rename_question",
      "plan_rename_unresolved",
      "plan_data_loss",
    ]);
  });

  it("accepts a recorded rename and lets data loss through when allowed", () => {
    const gate = gatePlan(plan, {
      allowDataLoss: true,
      hints: [{ from: "old", to: "new" }],
    });

    expect(gate.accepted).toHaveLength(1);
    expect(gate.questions).toHaveLength(1);
    expect(gate.blocked).toBe(false);
    expect(
      gate.issues.find((issue) => issue.code === "plan_data_loss")?.severity,
    ).toBe("warning");
  });

  it("never accepts an ambiguous candidate", () => {
    const gate = gatePlan(plan, { hints: [{ from: "m", to: "n" }] });

    expect(gate.accepted).toEqual([]);
  });

  it("rejects an unqualified rename hint that matches multiple tables", () => {
    const multiPlan: PlanLike = {
      actions: [],
      deltas: [],
      renameCandidates: [
        {
          kind: "column",
          from: "column:public.orders.title",
          to: "column:public.orders.name",
          status: "unambiguous",
        },
        {
          kind: "column",
          from: "column:public.invoices.title",
          to: "column:public.invoices.name",
          status: "unambiguous",
        },
      ],
    };

    const rejected = gatePlan(multiPlan, {
      hints: [{ from: "title", to: "name" }],
    });

    expect(rejected.accepted).toEqual([]);
    expect(rejected.ambiguousHints).toEqual([{ from: "title", to: "name" }]);
    expect(rejected.blocked).toBe(true);
    expect(
      rejected.issues.some(
        (issue) =>
          issue.code === "plan_rename_hint_ambiguous" &&
          issue.severity === "error",
      ),
    ).toBe(true);

    const qualified = gatePlan(multiPlan, {
      hints: [{ from: "public.orders.title", to: "public.orders.name" }],
    });

    expect(qualified.ambiguousHints).toEqual([]);
    expect(qualified.blocked).toBe(false);
    expect(qualified.accepted).toHaveLength(1);
    expect(qualified.accepted[0]?.from).toBe("column:public.orders.title");
  });

  it("preserves quoted identifiers with case and spaces", () => {
    const hints = parseRenameHints(
      '-- bsb: rename "My Schema"."Order Items"."Old Title" -> "My Schema"."Order Items"."New Title"',
    );

    expect(hints).toEqual([
      {
        from: '"My Schema"."Order Items"."Old Title"',
        to: '"My Schema"."Order Items"."New Title"',
      },
    ]);

    const quotedPlan: PlanLike = {
      actions: [],
      deltas: [],
      renameCandidates: [
        {
          kind: "column",
          from: 'column:"My Schema"."Order Items"."Old Title"',
          to: 'column:"My Schema"."Order Items"."New Title"',
          status: "unambiguous",
        },
        {
          kind: "column",
          from: 'column:"My Schema"."Order Items"."old title"',
          to: 'column:"My Schema"."Order Items"."new title"',
          status: "unambiguous",
        },
      ],
    };

    const gate = gatePlan(quotedPlan, { hints });

    expect(gate.accepted).toHaveLength(1);
    expect(gate.accepted[0]?.from).toBe(
      'column:"My Schema"."Order Items"."Old Title"',
    );
    expect(gate.questions).toHaveLength(1);
  });

  it("distinguishes ordinary drops from destructive operations", () => {
    const dropPlan: PlanLike = {
      actions: [
        { sql: "drop index public.idx_old", verb: "drop", dataLoss: "none" },
        {
          sql: "drop policy p on public.items",
          verb: "drop",
          dataLoss: "none",
        },
      ],
      deltas: [],
      renameCandidates: [],
    };

    const gate = gatePlan(dropPlan);

    expect(gate.ordinaryDrops).toHaveLength(2);
    expect(gate.destructive).toEqual([]);
    expect(gate.blocked).toBe(false);
  });

  describe("access widening", () => {
    const opened: PlanLike = {
      actions: [],
      renameCandidates: [],
      deltas: [
        {
          verb: "set",
          // SAFETY: a table id as pg-delta writes it.
          id: { kind: "table", schema: "public", name: "todos" } as PlanIdLike,
          attr: "rowSecurity",
          from: true,
          to: false,
        },
      ],
    };

    it("blocks on its own flag, not on --allow-data-loss", () => {
      const gate = gatePlan(opened, { allowDataLoss: true });

      expect(gate.blocked).toBe(true);
      expect(gate.destructive).toEqual([]);
      expect(gate.issues.map(({ code }) => code)).toEqual([
        "plan_access_widening",
      ]);
      expect(gatePlan(opened, { allowAccessWidening: true }).blocked).toBe(
        false,
      );
    });

    it("leaves data loss to its own flag", () => {
      const destructive: PlanLike = {
        ...opened,
        actions: [
          { sql: "drop table a;", verb: "drop", dataLoss: "destructive" },
        ],
      };

      expect(gatePlan(destructive, { allowAccessWidening: true }).blocked).toBe(
        true,
      );
      expect(
        gatePlan(destructive, {
          allowAccessWidening: true,
          allowDataLoss: true,
        }).blocked,
      ).toBe(false);
    });
  });
});
