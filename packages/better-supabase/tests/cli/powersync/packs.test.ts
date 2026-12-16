import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { parse } from "yaml";

import type {
  PackResolvedTable,
  PackSource,
} from "../../../src/cli/powersync/packs.ts";
import type { OfflinePack } from "../../../src/powersync/index.ts";

import {
  accessTerms,
  branches,
  compilePack,
  selectPolicies,
} from "../../../src/cli/powersync/packs.ts";
import { powersyncOutput } from "../../../src/cli/powersync/streams.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { moduleLayout, renderBlocks } from "../../../src/sql/index.ts";
import {
  inspectionVisit,
  maintenanceRound,
} from "../../fixtures/field-rounds.ts";
import { technicianDay } from "../../fixtures/technician-day.ts";

const BLOCKS = [
  "memberships",
  "organizations",
  "permissions",
  "dispatch",
  "tasks",
  "contacts",
  "assets",
  "forms",
  "signatures",
  "catalog",
] as const;

async function compiled(
  blocks: Readonly<Record<string, { readonly model?: "catalog" }>> = {},
) {
  const config = resolveConfig(
    {
      blocks: Object.fromEntries(
        BLOCKS.map((name) => [name, blocks[name] ?? {}]),
      ),
    },
    "/p",
  );

  const layout = moduleLayout(config);

  return powersyncOutput({
    files: renderBlocks(config.blockNames, layout),
    instances: [],
    packs: [technicianDay],
    layout,
    installed: config.blockNames,
    importFrom: "@powersync/common",
  });
}

const output = await compiled();

describe("the technician day pack", () => {
  it("compiles to the golden sync stream", async () => {
    await expect(output.streams).toMatchFileSnapshot(
      "__golden__/technician-day-streams.yaml",
    );
  });

  it("is the pack the blocks example declares", () => {
    const body = (url: URL): string =>
      readFileSync(url, "utf-8")
        .split("\n")
        .filter((line) => !line.startsWith("import "))
        .join("\n");

    expect(
      body(new URL("../../fixtures/technician-day.ts", import.meta.url)),
    ).toBe(
      body(
        new URL(
          "../../../../../apps/examples/blocks/src/technician-day.ts",
          import.meta.url,
        ),
      ),
    );
  });

  it("is a sync streams document: CTEs of one column, then one query per table", () => {
    // SAFETY: the test checks every field it reads.
    const document = parse(output.streams) as {
      readonly config: { readonly edition: number };
      readonly streams: Readonly<
        Record<
          string,
          {
            readonly with: Readonly<Record<string, string>>;
            readonly queries: readonly string[];
          }
        >
      >;
    };

    const stream = document.streams["technician_day"]!;

    expect(Object.keys(stream).toSorted()).toStrictEqual(["queries", "with"]);

    for (const query of Object.values(stream.with)) {
      expect(query).toMatch(
        /^SELECT [a-z_]+ FROM [a-z_]+\.[a-z_]+ WHERE user_id = auth\.user_id\(\)/,
      );
    }

    for (const query of stream.queries) {
      expect(query).toMatch(/^SELECT \* FROM [a-z_]+\.[a-z_]+ WHERE /);
      expect(query).not.toMatch(
        /\bJOIN\b|;|subscription\.parameter\('(?!from'|to')/,
      );
    }
  });

  it("subscribes with the pack's parameters instead of automatically", () => {
    expect(output.streams).toContain("  technician_day:\n    with:\n");
    expect(output.streams).not.toContain("auto_subscribe");
  });

  it("keeps every table to the rows its select policy lets the user read", () => {
    const queries = output.streams
      .split("\n")
      .filter((line) => line.startsWith("      - "));

    expect(queries).toHaveLength(Object.keys(technicianDay.tables).length);

    // The job's own policy: the assigned technician, or a dispatch reader.
    expect(queries[0]).toContain(
      "WHERE (technician_id = auth.user_id() OR tenant_id IN readers_dispatch_read) AND technician_id = auth.user_id()",
    );

    // A worksheet: a forms reviewer, or the technician who fills it in.
    expect(output.streams).toContain(
      "form_submissions WHERE (tenant_id IN readers_forms_review OR respondent_id = auth.user_id())",
    );

    for (const query of queries) {
      expect(query).toMatch(
        / WHERE \(?(?:tenant_id IN readers_|[a-z_]+ = auth\.user_id\(\))/,
      );
    }

    expect(output.streams).toContain(
      "readers_dispatch_read: \"SELECT organization_id FROM better_supabase.memberships WHERE user_id = auth.user_id() AND disabled_at IS NULL AND (role = 'owner' OR role = 'admin' OR role = 'member')\"",
    );
  });

  it("publishes the pack tables and writes their PowerSync tables and names", () => {
    expect(output.published).toContain("better_supabase.work_orders");
    expect(output.published).toContain("better_supabase.signatures");
    expect(output.schema).toContain("export const work_orders = new Table({");
    expect(output.schema).toContain("export const packTables = {");
    expect(output.schema).toContain(
      '    jobs: { table: "work_orders", columns: { id: "id", tenant: "tenant_id",',
    );
    expect(output.packs).toStrictEqual({
      technician_day: {
        jobs: "work_orders",
        parts: "work_order_parts",
        tasks: "tasks",
        checklist: "task_checklist_items",
        customers: "companies",
        assets: "assets",
        worksheets: "form_submissions",
        templates: "form_versions",
        signature_requests: "signature_requests",
        signatures: "signatures",
        catalog: "product_variants",
      },
    });
  });

  it("states only the user terms when roles don't decide reads", async () => {
    await expect(
      compiled({ permissions: { model: "catalog" } }),
    ).rejects.toThrow(
      "gen.powersync: pack technician_day: parts: no select policy on better_supabase.work_order_parts grants reads",
    );
  });
});

describe("the maintenance and inspection packs", () => {
  async function rounds(
    packs: readonly OfflinePack[],
    permissions: { readonly model?: "catalog" } = {},
  ) {
    const config = resolveConfig(
      {
        blocks: {
          memberships: {},
          organizations: {},
          permissions,
          dispatch: {},
          assets: {},
          forms: {},
          maintenance: {},
          inspections: {},
        },
      },
      "/p",
    );

    const layout = moduleLayout(config);

    return powersyncOutput({
      files: renderBlocks(config.blockNames, layout),
      instances: [],
      packs,
      layout,
      installed: config.blockNames,
      importFrom: "@powersync/common",
    });
  }

  it("compile to the golden sync streams", async () => {
    const { streams } = await rounds([maintenanceRound, inspectionVisit]);

    await expect(streams).toMatchFileSnapshot(
      "__golden__/field-rounds-streams.yaml",
    );
  });

  it("are the packs the blocks example declares", () => {
    const body = (url: URL): string =>
      readFileSync(url, "utf-8")
        .split("\n")
        .filter((line) => !line.startsWith("import "))
        .join("\n");

    expect(
      body(new URL("../../fixtures/field-rounds.ts", import.meta.url)),
    ).toBe(
      body(
        new URL(
          "../../../../../apps/examples/blocks/src/field-rounds.ts",
          import.meta.url,
        ),
      ),
    );
  });

  it("sync an inspection to its team without a role that reads every one", async () => {
    const { tables: all } = inspectionVisit;

    const { streams } = await rounds(
      [
        {
          ...inspectionVisit,
          tables: {
            inspections: all["inspections"]!,
            findings: all["findings"]!,
          },
        },
      ],
      { model: "catalog" },
    );

    expect(streams).toContain(
      'by_inspection_role: "SELECT inspection_id FROM better_supabase.inspection_members WHERE user_id = auth.user_id()"',
    );
    expect(streams).toContain(
      "better_supabase.inspections WHERE id IN by_inspection_role AND",
    );
    expect(streams).toContain(
      "better_supabase.inspection_findings WHERE inspection_id IN by_inspection_role AND",
    );
  });
});

describe("selectPolicies and accessTerms", () => {
  const sql = `
create policy p_read on "s"."t"
  for select to authenticated
  using ("owner_id" = (select auth.uid()) or ("tenant_id" = any(array(select s.tenant_ids_with('x.read'))) or "shared" = true));
create policy p_scope on "s"."t" as restrictive for select to public using (
  "tenant_id" = any(array(select s.member_organization_ids())) or ("owner_id" = (select auth.uid()))
);
create policy p_insert on "s"."t" for insert to authenticated with check (true);
`;

  const policies = selectPolicies([sql]).get("s.t")!;

  it("reads the permissive and restrictive select policies", () => {
    expect(policies.permissive).toHaveLength(1);
    expect(policies.restrictive).toHaveLength(1);
  });

  it("flattens nested or branches", () => {
    expect(branches("a or (b or (c))")).toStrictEqual(["a", "b", "c"]);
    expect(branches("(a and (b or c))")).toStrictEqual(["a and (b or c)"]);
  });

  it("states the user and tenant read branches the restrictive policy admits", () => {
    expect(accessTerms(policies)).toStrictEqual([
      { kind: "user", column: "owner_id" },
      { kind: "readers", column: "tenant_id", key: "x.read" },
    ]);
  });

  it("states a membership check only when every restrictive policy has it", () => {
    const check = '"s"."team_role"("id") is not null';
    const term = { kind: "members", column: "id", check: "team_role" };

    expect(
      accessTerms({ permissive: [check], restrictive: [`x or (${check})`] }),
    ).toStrictEqual([term]);
    expect(
      accessTerms({
        permissive: [check],
        restrictive: [
          '"tenant_id" = any(array(select s.member_organization_ids()))',
        ],
      }),
    ).toStrictEqual([]);
  });

  it("drops a branch a restrictive policy doesn't admit", () => {
    expect(
      accessTerms({
        permissive: policies.permissive,
        restrictive: [
          '"tenant_id" = any(array(select s.member_organization_ids()))',
        ],
      }),
    ).toStrictEqual([{ kind: "readers", column: "tenant_id", key: "x.read" }]);
  });
});

describe("compilePack", () => {
  const table = (
    qualified: string,
    columns: Record<string, string>,
  ): PackResolvedTable => ({
    qualified,
    columns: new Map(Object.entries(columns)),
    types: new Map(Object.values(columns).map((column) => [column, "text"])),
  });

  const tables: Record<string, PackResolvedTable> = {
    "dispatch.workOrders": table("s.work_orders", {
      id: "id",
      tenant: "tenant_id",
      technician: "technician_id",
    }),
    "dispatch.parts": table("s.work_order_parts", {
      id: "id",
      tenant: "tenant_id",
      workOrder: "work_order_id",
    }),
    "dispatch.stops": table("s.stops", {
      tenant: "tenant_id",
      workOrder: "work_order_id",
    }),
  };

  const source = (
    using = "\"tenant_id\" = any(array(select s.tenant_ids_with('dispatch.read')))",
  ): PackSource => ({
    table: (_instance, block, name) =>
      tables[`${block}.${name}`] ?? `no ${name}`,
    policies: () => ({ permissive: [using], restrictive: [] }),
    readers: (_instance, _block, key) => `SELECT org FROM m WHERE k = '${key}'`,
  });

  const pack = (tablesOf: OfflinePack["tables"], parameters?: string[]) => ({
    apiVersion: 1 as const,
    name: "p",
    tables: tablesOf,
    ...(parameters === undefined ? {} : { parameters }),
  });

  it("joins a child to its parent's rows and shares one CTE per key", () => {
    const result = compilePack(
      pack({
        jobs: { table: "dispatch.workOrders", where: { technician: "user" } },
        parts: {
          table: "dispatch.parts",
          via: { pack: "jobs", on: { workOrder: "id" } },
        },
      }),
      source(),
    );

    expect(result.with).toStrictEqual({
      readers_dispatch_read: "SELECT org FROM m WHERE k = 'dispatch.read'",
    });
    expect(result.tables.map((each) => each.query)).toStrictEqual([
      "SELECT * FROM s.work_orders WHERE tenant_id IN readers_dispatch_read AND technician_id = auth.user_id()",
      "SELECT * FROM s.work_order_parts WHERE tenant_id IN readers_dispatch_read AND work_order_id IN (SELECT id FROM s.work_orders WHERE tenant_id IN readers_dispatch_read AND technician_id = auth.user_id())",
    ]);
  });

  it("writes every condition form", () => {
    const [jobs] = compilePack(
      pack(
        {
          jobs: {
            table: "dispatch.workOrders",
            where: {
              id: { in: ["a", "b"] },
              technician: { notNull: true },
              tenant: { gt: 1, lte: { parameter: "max" } },
            },
          },
        },
        ["max"],
      ),
      source(),
    ).tables;

    expect(jobs!.query).toBe(
      "SELECT * FROM s.work_orders WHERE tenant_id IN readers_dispatch_read AND (id = 'a' OR id = 'b') AND technician_id IS NOT NULL AND tenant_id > 1 AND tenant_id <= subscription.parameter('max')",
    );
  });

  it("leaves out a check no table declares as its membership", () => {
    const spec = pack({ jobs: { table: "dispatch.workOrders" } });
    const using = `s.busy("id") is not null`;

    expect(() => compilePack(spec, source(using))).toThrow(
      "no select policy on s.work_orders grants reads",
    );
    expect(() =>
      compilePack(spec, { ...source(using), members: () => undefined }),
    ).toThrow("no select policy on s.work_orders grants reads");
    expect(
      compilePack(spec, {
        ...source(using),
        members: () => "SELECT job FROM s.crew",
      }).with,
    ).toStrictEqual({ by_busy: "SELECT job FROM s.crew" });
  });

  it("refuses what a stream can't keep to the user's rows", () => {
    const one =
      (spec: OfflinePack["tables"][string], parameters?: string[]) => () =>
        compilePack(pack({ jobs: spec }, parameters), source());

    expect(
      one({ table: "dispatch.workOrders", where: { nope: "user" } }),
    ).toThrow("jobs: dispatch.workOrders has no column nope");
    expect(
      one({
        table: "dispatch.workOrders",
        where: { technician: { equals: { parameter: "who" } } },
      }),
    ).toThrow("reads the parameter who, which the pack doesn't declare");
    expect(one({ table: "dispatch.stops" })).toThrow(
      "has no id column, which PowerSync keys its rows by",
    );
    expect(one({ table: "dispatch.missing" })).toThrow("jobs: no missing");
    expect(() =>
      compilePack(
        pack({ jobs: { table: "dispatch.workOrders" } }),
        source("coalesce(s.can_subject('x', id, 'read'), false)"),
      ),
    ).toThrow("no select policy on s.work_orders grants reads");
    expect(() =>
      compilePack(
        pack({
          a: {
            table: "dispatch.workOrders",
            via: { pack: "b", on: { id: "id" } },
          },
          b: { table: "dispatch.parts", via: { pack: "a", on: { id: "id" } } },
        }),
        source(),
      ),
    ).toThrow("the joins loop: a -> b -> a");
  });
});

describe("packs over a smaller install", () => {
  async function small(
    pack: OfflinePack,
    memberships: Readonly<Record<string, unknown>> = {},
    without?: string,
  ) {
    const config = resolveConfig(
      {
        blocks: {
          memberships: { options: memberships },
          organizations: {},
          permissions: {},
          dispatch: {},
        },
      },
      "/p",
    );

    const layout = moduleLayout(config);

    return powersyncOutput({
      files: renderBlocks(config.blockNames, layout).filter(
        (file) => (file.instance ?? file.module) !== without,
      ),
      instances: [],
      packs: [pack],
      layout,
      installed: config.blockNames,
      importFrom: "@powersync/common",
    });
  }

  const jobs = (where: OfflinePack["tables"][string]["where"] = {}) => ({
    apiVersion: 1 as const,
    name: "jobs",
    tables: { jobs: { table: "dispatch.workOrders", where } },
  });

  it("subscribes automatically without parameters and writes `in` lists as equalities", async () => {
    const { streams } = await small(
      jobs({ status: { in: ["done"] }, priority: { in: [] } }),
    );

    expect(streams).toContain("  jobs:\n    auto_subscribe: true\n");
    expect(streams).toContain("AND status = 'done' AND FALSE");
  });

  it("reads the roles from the role set table when members hold several", async () => {
    const { streams } = await small(jobs(), { roles: { many: true } });

    expect(streams).toContain(
      "readers_dispatch_read: \"SELECT organization_id FROM better_supabase.membership_roles WHERE user_id = auth.user_id() AND (role = 'owner' OR role = 'admin' OR role = 'member') AND organization_id IN (SELECT organization_id FROM better_supabase.memberships WHERE user_id = auth.user_id() AND disabled_at IS NULL)\"",
    );
  });

  it("names a table the block lacks and an instance the config doesn't install", async () => {
    await expect(
      small({
        apiVersion: 1,
        name: "p",
        tables: { jobs: { table: "dispatch.nope" } },
      }),
    ).rejects.toThrow("jobs: the dispatch block has no table nope");

    await expect(
      small({
        apiVersion: 1,
        name: "p",
        tables: { jobs: { table: "dispatch.workOrders", instance: "field" } },
      }),
    ).rejects.toThrow("jobs: the block instance field is not installed");

    // Without the config, no instance counts as installed.
    await expect(
      powersyncOutput({
        files: [],
        instances: [],
        packs: [jobs()],
        importFrom: "@powersync/common",
      }),
    ).rejects.toThrow("jobs: the block instance dispatch is not installed");
  });

  it("refuses a read check without the memberships files, and a table the files don't create", async () => {
    const parts = {
      apiVersion: 1 as const,
      name: "p",
      tables: { parts: { table: "dispatch.parts" } },
    };

    await expect(small(parts, {}, "memberships")).rejects.toThrow(
      "parts: no select policy on better_supabase.work_order_parts grants reads",
    );
    await expect(small(parts, {}, "dispatch")).rejects.toThrow(
      "parts: the rendered dispatch files create no better_supabase.work_order_parts",
    );
  });
});

describe("compilePack on a pack that skipped definePack", () => {
  const source: PackSource = {
    table: () => ({
      qualified: "s.t",
      columns: new Map([["id", "id"]]),
      types: new Map([["id", "uuid"]]),
    }),
    policies: () => ({
      permissive: ['(select auth.uid()) = "id"'],
      restrictive: [],
    }),
    readers: () => undefined,
  };

  it("names a join to a missing table or on no column", () => {
    expect(() =>
      compilePack(
        {
          apiVersion: 1,
          name: "p",
          tables: { a: { table: "x.t", via: { pack: "b", on: { id: "id" } } } },
        },
        source,
      ),
    ).toThrow("a joins b, which is not a table of the pack");
    expect(() =>
      compilePack(
        {
          apiVersion: 1,
          name: "p",
          tables: {
            a: { table: "x.t" },
            b: { table: "x.t", via: { pack: "a", on: {} } },
          },
        },
        source,
      ),
    ).toThrow("b joins a on no column");
  });

  it("states a user check written with the uid first", () => {
    expect(
      compilePack(
        { apiVersion: 1, name: "p", tables: { a: { table: "x.t" } } },
        source,
      ).tables[0]!.query,
    ).toBe("SELECT * FROM s.t WHERE id = auth.user_id()");
  });
});
