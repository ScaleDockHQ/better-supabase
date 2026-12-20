import { describe, expect, it } from "vitest";

import type { BlockSql } from "../../src/sql/module-types.ts";

import { createModuleContext } from "../../src/sql/context.ts";
import { SQL_MODULES } from "../../src/sql/registry.ts";
import {
  UpgradeFloorError,
  upgradeFloor,
} from "../../src/sql/upgrade-floor.ts";
import {
  adoptedTablesOf,
  deprecationWrappers,
  moduleDeprecations,
  upgradePlan,
} from "../../src/sql/upgrade.ts";

const widget: BlockSql = {
  name: "widget",
  title: "Widget",
  description: "A test module.",
  requires: [],
  target: "schema",
  sql: "select 1;",
  build: () => "select 1;",
  version: 4,
  modes: ["managed", "custom"],
  upgrades: [
    {
      from: 3,
      description: "Renames count to total.",
      sql: (ctx) =>
        `alter table ${ctx.schema}.widgets rename column count to total;`,
    },
    {
      from: 1,
      description: "Renames the table.",
      sql: () => "alter table a rename to b;",
    },
    { from: 2, description: "Nothing to run.", sql: () => "  " },
  ],
  deprecated: [
    {
      kind: "function",
      symbol: "better_supabase.widget_count",
      use: "better_supabase.widget_total()",
      since: "0.5.0",
      wrapper: (ctx) =>
        `create or replace function ${ctx.schema}.widget_count() returns int language sql as $$ select ${ctx.schema}.widget_total() $$;\ncomment on function ${ctx.schema}.widget_count() is 'deprecated: use widget_total()';`,
    },
    {
      kind: "claim",
      symbol: "widget_ids",
      use: "widgets",
      since: "0.3.0",
      removed: "0.4.0",
    },
    {
      kind: "function",
      symbol: "better_supabase.old_widget",
      use: "nothing",
      since: "0.5.0",
    },
  ],
};

const modules = { widget };

describe("upgradePlan", () => {
  it("orders the steps from the installed version to the current one", () => {
    expect(
      upgradePlan([{ module: "widget", version: 2 }], {}, modules),
    ).toEqual([
      {
        module: "widget",
        from: 2,
        to: 4,
        steps: [
          { from: 2, description: "Nothing to run.", sql: "", adopted: [] },
          {
            from: 3,
            description: "Renames count to total.",
            sql: 'alter table "better_supabase".widgets rename column count to total;',
            adopted: [],
          },
        ],
      },
    ]);
  });

  it("renders steps for the module's configured schema", () => {
    const [plan] = upgradePlan(
      [{ module: "widget", version: 3 }],
      { modules: { widget: { schema: "app" } } },
      modules,
    );

    expect(plan!.steps.map((step) => step.sql)).toEqual([
      'alter table "app".widgets rename column count to total;',
    ]);
  });

  it("renders steps with the provider's scope id type", () => {
    const typed: BlockSql = {
      ...widget,
      upgrades: [
        {
          from: 3,
          description: "Retypes the tenant.",
          sql: (ctx) => `alter table w alter column t type ${ctx.idType};`,
        },
      ],
    };

    const accessProvider = {
      name: "stub",
      scope: "organization",
      idType: "bigint",
      functions: { idsWith: "authz.ids({permission})", isPlatform: "false" },
    } as const;

    const [plan] = upgradePlan(
      [{ module: "widget", version: 3 }],
      { accessProvider },
      { widget: typed },
    );

    expect(plan!.steps[0]!.sql).toBe(
      "alter table w alter column t type bigint;",
    );
  });

  it("skips current, unknown and custom-mode modules", () => {
    expect(
      upgradePlan([{ module: "widget", version: 4 }], {}, modules),
    ).toEqual([]);
    expect(upgradePlan([{ module: "nope", version: 1 }], {}, modules)).toEqual(
      [],
    );
    expect(
      upgradePlan(
        [{ module: "widget", version: 1 }],
        { modules: { widget: { mode: "custom" } } },
        modules,
      ),
    ).toEqual([]);
  });

  it("refuses a module below its version in the floor release", () => {
    expect(() => upgradePlan([{ module: "memberships", version: 1 }])).toThrow(
      UpgradeFloorError,
    );
  });
});

describe("NAMES.migrations", () => {
  const comments = SQL_MODULES["comments"]!;

  // A later release that moves a table: one version past the floor.
  const moved: BlockSql = {
    ...comments,
    version: comments.version! + 1,
    names: {
      ...comments.names!,
      migrations: [
        {
          from: comments.version!,
          description:
            "Renames comment_links to comment_tasks and work_item_id to task_id.",
          table: "tasks",
          was: "comment_links",
          columns: { task: "work_item_id" },
        },
      ],
    },
  };

  const steps = (layout: object): string[] =>
    upgradePlan([{ module: "comments", version: comments.version! }], layout, {
      ...SQL_MODULES,
      comments: moved,
    })[0]!.steps.map((step) => step.sql);

  it("renames the declared table and columns before the module's own steps", () => {
    const [first] = steps({});

    expect(first).toContain(
      'alter table "better_supabase"."comment_links" rename to "comment_tasks"',
    );
    expect(first).toContain('rename column "work_item_id" to "task_id"');
  });

  it("follows the config's table rename", () => {
    expect(
      steps({
        modules: { comments: { tables: { tasks: "comment_todos" } } },
      })[0],
    ).toContain(
      'alter table "better_supabase"."comment_links" rename to "comment_todos"',
    );
  });

  it("skips installs at or past the move", () => {
    expect(
      upgradePlan(
        [{ module: "comments", version: comments.version! + 1 }],
        {},
        { ...SQL_MODULES, comments: moved },
      ),
    ).toEqual([]);
  });
});

describe("deprecations", () => {
  it("writes wrappers only for symbols not removed yet", () => {
    const ctx = createModuleContext("widget", () => undefined);
    const wrappers = deprecationWrappers(widget, ctx);

    expect(wrappers).toContain(
      "-- Deprecated since 0.5.0: use better_supabase.widget_total().",
    );
    expect(wrappers).toContain(
      'comment on function "better_supabase".widget_count()',
    );
    expect(wrappers).not.toContain("widget_ids");
    expect(wrappers).not.toContain("old_widget");

    const { deprecated: _, ...plain } = widget;

    expect(deprecationWrappers(plain, ctx)).toBe("");
  });

  it("lists every deprecated symbol with its module", () => {
    expect(moduleDeprecations(modules).map((entry) => entry.symbol)).toEqual([
      "better_supabase.widget_count",
      "widget_ids",
      "better_supabase.old_widget",
    ]);
    expect(moduleDeprecations()).toContainEqual(
      expect.objectContaining({
        module: "memberships",
        symbol: "better_supabase.current_org_id",
        removed: "0.2.0",
      }),
    );
  });
});

describe("module upgrade steps", () => {
  it.each(Object.values(SQL_MODULES))(
    "keeps no step or table move of $name below the floor",
    (module) => {
      const floor = upgradeFloor(module.name);

      const starts = [
        ...(module.upgrades ?? []),
        ...(module.names?.migrations ?? []),
      ].map((step) => step.from);

      expect(starts.filter((from) => from < floor)).toEqual([]);
    },
  );

  it.each(Object.values(SQL_MODULES))(
    "plans every version of $name from its floor",
    (module) => {
      const to = module.version ?? 1;
      const floor = upgradeFloor(module.name);

      const plan = upgradePlan([{ module: module.name, version: floor }], {
        modules: {},
      });

      expect(plan.map((entry) => [entry.from, entry.to])).toEqual(
        floor === to ? [] : [[floor, to]],
      );

      expect(
        (plan[0]?.steps ?? []).filter((step) => step.description === ""),
      ).toEqual([]);
    },
  );
});

describe("module upgrade step constraints", () => {
  const CONSTRAINT =
    /\b(add|drop|validate)\s+constraint\s+(?:if\s+exists\s+)?("[^"]+"|[\w$]+)/gi;

  it.each(Object.values(SQL_MODULES).filter((module) => module.upgrades))(
    "names the checks of $name as the module file does, and drops each once",
    (module) => {
      const plan = upgradePlan(
        [{ module: module.name, version: upgradeFloor(module.name) }],
        { modules: {} },
      );

      for (const step of plan[0]?.steps ?? []) {
        const found = [...step.sql.matchAll(CONSTRAINT)].map(
          ([, verb, name]) => [verb!.toLowerCase(), name!.replaceAll('"', "")],
        );

        expect(
          found.filter(
            ([, name]) => !name!.startsWith("bsb_") && name!.endsWith("_check"),
          ),
        ).toEqual([]);

        const drops = found
          .filter(([verb]) => verb === "drop")
          .map(([, name]) => name);

        expect(drops).toEqual([...new Set(drops)]);
      }
    },
  );

  it("replaces the impersonation ended_by check in place", () => {
    const [plan] = upgradePlan([{ module: "impersonation", version: 3 }], {
      modules: {},
    });

    const sql = plan!.steps.map((step) => step.sql).join("\n");

    expect(
      sql.match(
        /drop constraint if exists bsb_support_sessions_ended_by_check;/g,
      ),
    ).toHaveLength(1);
    expect(sql).toContain(
      "add constraint bsb_support_sessions_ended_by_check check (\"ended_by\" in ('admin', 'expired', 'revoked', 'grant_revoked'));",
    );
    expect(sql).not.toMatch(/\bsupport_sessions_ended_by_check/);
  });
});

describe("upgrade steps over the app's own tables", () => {
  it("names the entries of ownTables a statement mentions, quoted or not", () => {
    const own = {
      "public.my_sessions": "schema/sessions.sql",
      "audit.log": "schema/log.sql",
      "public.other": "schema/other.sql",
    };

    expect(
      adoptedTablesOf(
        'alter table "public"."my_sessions" add column x int;\ninsert into audit.log select 1;\nselect * from public.other_things;',
        own,
      ),
    ).toEqual(["audit.log", "public.my_sessions"]);
    expect(adoptedTablesOf("select 1;", own)).toEqual([]);
    expect(adoptedTablesOf("select 1;", undefined)).toEqual([]);
  });

  it("alters the mapped table and lists it on the step", () => {
    const plan = upgradePlan([{ module: "impersonation", version: 3 }], {
      modules: {
        impersonation: { tables: { sessions: "public.my_sessions" } },
      },
      ownTables: { "public.my_sessions": "schema/sessions.sql" },
    });

    const [step] = plan[0]!.steps;

    expect(step!.sql).toContain(
      'alter table "public"."my_sessions" add column if not exists',
    );
    expect(step!.adopted).toEqual(["public.my_sessions"]);
  });

  it("lists nothing for a table the block owns", () => {
    const plan = upgradePlan([{ module: "impersonation", version: 3 }], {});

    expect(plan[0]!.steps.every((step) => step.adopted.length === 0)).toBe(
      true,
    );
  });
});

describe("the basis points steps", () => {
  const stepsOf = (layout: Parameters<typeof upgradePlan>[1]): string =>
    upgradePlan([{ module: "sla", version: 1 }], layout)
      .flatMap((plan) => plan.steps)
      .map((step) => step.sql)
      .join("\n");

  it("convert the columns and the escalation steps of the module's tables", () => {
    const sql = stepsOf({});

    expect(sql).toContain('round("warn_at_percent" * 100)');
    expect(sql).toContain("jsonb_build_object('atBps'");
  });

  it("leave a table of the app alone", () => {
    const sql = stepsOf({
      ownTables: { "public.sla_policies": "supabase/schemas/sla.sql" },
      modules: {
        sla: {
          tables: { policies: "public.sla_policies" },
          columns: { policies: { escalations: null } },
        },
      },
    });

    expect(sql).not.toContain("warn_at");
    expect(sql).not.toContain("atBps");
    expect(sql).toContain("at_bps");
  });
});
