import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { createTasks } from "../../src/blocks/tasks/index.ts";
import { withBlockSubjects } from "../../src/config/block-subjects.ts";
import { sqlTransport } from "../../src/core/block-transport.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const MODULES = [
  "organizations",
  "outbox",
  "notifications",
  "subjects",
  "rank",
  "relations",
  "pipelines",
  "tasks",
];

const LAYOUT: BlockSqlLayout = {
  subjects: withBlockSubjects({}, ["tasks"], {
    tasks: { tables: { projects: "work_projects" } },
  }),
  modules: {
    tasks: {
      tables: { projects: "work_projects" },
      options: { maxAssignees: 0, identifiers: "project" },
    },
  },
};

interface ExplainPlanNode {
  readonly "Node Type": string;
  readonly "Index Name"?: string;
  readonly "Shared Hit Blocks"?: number;
  readonly "Shared Read Blocks"?: number;
  readonly "Local Hit Blocks"?: number;
  readonly "Local Read Blocks"?: number;
  readonly Plans?: readonly ExplainPlanNode[];
}

interface ExplainRoot {
  readonly Plan: ExplainPlanNode;
  readonly "Execution Time": number;
}

function collectNodeTypes(node: ExplainPlanNode): string[] {
  const own = [
    node["Index Name"] === undefined
      ? node["Node Type"]
      : `${node["Node Type"]}(${node["Index Name"]})`,
  ];

  return [
    ...own,
    ...(node.Plans ?? []).flatMap((child) => collectNodeTypes(child)),
  ];
}

function totalBuffers(node: ExplainPlanNode): number {
  const own =
    (node["Shared Hit Blocks"] ?? 0) +
    (node["Shared Read Blocks"] ?? 0) +
    (node["Local Hit Blocks"] ?? 0) +
    (node["Local Read Blocks"] ?? 0);

  return (
    own +
    (node.Plans ?? []).reduce((sum, child) => sum + totalBuffers(child), 0)
  );
}

describe.skipIf(!live)("task invoker visibility and query plans", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("enforces RLS and table grants on page_milestones and iteration_burnup across member, unrelated tenant and service role", async () => {
    const s = await BlockSession.open(pool);

    try {
      const ownerA = await s.user("owner-a");
      const memberA = await s.user("member-a");
      const outsiderB = await s.user("outsider-b");

      await s.install(MODULES, LAYOUT);

      const orgA = await s.organization(ownerA, { member: memberA });
      await s.organization(outsiderB);

      const transport = sqlTransport(s.sql);
      const tasks = createTasks({ transport });

      // Seed a project, milestone, iteration, burnup snapshot and private cadence in Tenant A.
      await s.as(ownerA);

      const project = await tasks
        .saveProject({
          organizationId: orgA,
          project: { name: "Platform v2", key: "PLAT" },
        })
        .orThrow();

      const milestone = await s.value<{ id: string; name: string }>(
        "better_supabase.save_milestone($1, null, $2::jsonb)",
        [orgA, JSON.stringify({ projectId: project.id, name: "GA Release" })],
      );

      const iteration = await tasks
        .saveIteration({
          organizationId: orgA,
          iteration: {
            name: "Sprint 1",
            startsOn: Temporal.PlainDate.from("2026-12-01"),
            endsOn: Temporal.PlainDate.from("2026-12-14"),
          },
        })
        .orThrow();

      await s.client.query(
        `insert into better_supabase.iteration_snapshots
          (tenant_id, iteration_id, day, scope, started, completed)
         values ($1, $2, '2026-12-02', 10, 4, 2),
                ($1, $2, '2026-12-03', 10, 5, 5)`,
        [orgA, iteration.id],
      );

      await s.client.query(
        `insert into better_supabase.iteration_cadences
          (tenant_id, team_id, weeks, cooldown_days, start_weekday, upcoming, rollover)
         values ($1, $2, 2, 0, 1, 2, true)`,
        [orgA, crypto.randomUUID()],
      );

      // 1. Check table privileges: published invoker read tables are readable by authenticated, private cadence table stays locked.
      const privileges = await s.rows<{
        table_name: string;
        can_select: boolean;
      }>(
        `select t as table_name,
                has_table_privilege('authenticated', t, 'SELECT') as can_select
         from unnest(array[
           'better_supabase.milestones',
           'better_supabase.iteration_snapshots',
           'better_supabase.task_identifiers',
           'better_supabase.iteration_cadences'
         ]) as t`,
      );

      expect(privileges).toEqual([
        { table_name: "better_supabase.milestones", can_select: true },
        { table_name: "better_supabase.iteration_snapshots", can_select: true },
        { table_name: "better_supabase.task_identifiers", can_select: true },
        { table_name: "better_supabase.iteration_cadences", can_select: false },
      ]);

      // 2. As a project member (authenticated role with RLS active): invoker RPCs return Tenant A's rows.
      await s.asRole(memberA);

      const memberMilestones = await s.value<
        readonly { id: string; name: string }[]
      >("better_supabase.page_milestones($1)", [project.id]);

      expect(memberMilestones).toHaveLength(1);
      expect(memberMilestones[0]).toMatchObject({
        id: milestone.id,
        name: "GA Release",
      });

      const memberBurnup = await s.value<
        readonly {
          day: string;
          scope: number;
          started: number;
          completed: number;
        }[]
      >("better_supabase.iteration_burnup($1)", [iteration.id]);

      expect(memberBurnup).toEqual([
        { day: "2026-12-02", scope: 10, started: 4, completed: 2 },
        { day: "2026-12-03", scope: 10, started: 5, completed: 5 },
      ]);

      // Direct read of the private table fails with permission denied (42501).
      await s.client.query("savepoint cadence_priv");

      await expect(
        s.client.query(
          "select count(*) from better_supabase.iteration_cadences",
        ),
      ).rejects.toMatchObject({ code: "42501" });

      await s.client.query("rollback to savepoint cadence_priv");

      // 3. As an unrelated tenant (authenticated role with RLS active): both invoker RPCs return [].
      await s.asRole(outsiderB);

      const outsiderMilestones = await s.value<readonly unknown[]>(
        "better_supabase.page_milestones($1)",
        [project.id],
      );

      const outsiderBurnup = await s.value<readonly unknown[]>(
        "better_supabase.iteration_burnup($1)",
        [iteration.id],
      );

      expect(outsiderMilestones).toEqual([]);
      expect(outsiderBurnup).toEqual([]);

      // 4. As service_role: both invoker RPCs return the full expected data.
      await s.service();

      const serviceMilestones = await s.value<
        readonly { id: string; name: string }[]
      >("better_supabase.page_milestones($1)", [project.id]);

      const serviceBurnup = await s.value<readonly { day: string }[]>(
        "better_supabase.iteration_burnup($1)",
        [iteration.id],
      );

      expect(serviceMilestones).toHaveLength(1);
      expect(serviceMilestones[0]?.id).toBe(milestone.id);
      expect(serviceBurnup).toHaveLength(2);
    } finally {
      await s.close();
    }
  });

  it("measures before/after EXPLAIN (ANALYZE, BUFFERS) for invitation role lookup, AI chat tenant filter and task indexes", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(
        [
          "organizations",
          "permissions",
          "invitations",
          "ai-chat",
          ...MODULES.filter((m) => m !== "organizations"),
        ],
        LAYOUT,
      );

      const explain = async (
        sql: string,
        params: unknown[],
      ): Promise<ExplainRoot> => {
        const { rows } = await s.client.query<{ "QUERY PLAN": ExplainRoot[] }>(
          `explain (analyze, buffers, format json) ${sql}`,
          params,
        );

        return rows[0]!["QUERY PLAN"][0]!;
      };

      // --- 1. Invitation role lookup (id::text vs try_column_type) ---
      await s.client.query(`
        create temp table bench_roles (
          id uuid primary key,
          tenant_id uuid not null,
          key text not null
        ) on commit drop;
        create index bench_roles_key_idx on bench_roles (key);
      `);

      const tenantId = crypto.randomUUID();
      const targetRoleId = crypto.randomUUID();

      await s.client.query(
        `insert into bench_roles (id, tenant_id, key)
         select gen_random_uuid(), $1, 'role_' || g::text
         from generate_series(1, 5000) g`,
        [tenantId],
      );
      await s.client.query(
        "insert into bench_roles (id, tenant_id, key) values ($1, $2, 'member_special')",
        [targetRoleId, tenantId],
      );
      await s.client.query("analyze bench_roles");

      const roleBeforeSql =
        "select r.id from bench_roles r where (r.id::text = $1::text or r.key = $1::text) order by (r.id::text = $1::text) desc limit 1";

      const roleAfterSql =
        "select r.id from bench_roles r where (r.id = better_supabase.try_column_type($1::text, (null::bench_roles).id) or r.key = $1::text) order by coalesce(r.id = better_supabase.try_column_type($1::text, (null::bench_roles).id), false) desc limit 1";

      // Verify exact semantic equivalence for UUID, key fallback, non-UUID miss, and null.
      for (const probe of [
        targetRoleId,
        "member_special",
        "not-a-uuid",
        null,
      ]) {
        const beforeRows = await s.rows(roleBeforeSql, [probe]);
        const afterRows = await s.rows(roleAfterSql, [probe]);

        expect(afterRows).toEqual(beforeRows);
      }

      const roleBefore = await explain(roleBeforeSql, [targetRoleId]);
      const roleAfter = await explain(roleAfterSql, [targetRoleId]);

      expect(
        collectNodeTypes(roleBefore.Plan).some((n) => n.startsWith("Seq Scan")),
      ).toBe(true);
      expect(
        collectNodeTypes(roleAfter.Plan).some(
          (n) => n.includes("Index Scan") || n.includes("Bitmap Index Scan"),
        ),
      ).toBe(true);
      expect(totalBuffers(roleAfter.Plan)).toBeLessThan(
        totalBuffers(roleBefore.Plan),
      );

      // --- 2. AI chat tenant filtering (IS NOT DISTINCT FROM vs notDistinct expansion) ---
      await s.client.query(`
        create temp table bench_ai_projects (
          id uuid primary key,
          owner_id uuid not null,
          tenant_id uuid,
          updated_at timestamptz not null default now()
        ) on commit drop;
        create index bench_ai_projects_owner_tenant_idx on bench_ai_projects (owner_id, tenant_id, updated_at desc);
      `);

      const ownerId = crypto.randomUUID();
      const targetTenant = crypto.randomUUID();

      await s.client.query(
        `insert into bench_ai_projects (id, owner_id, tenant_id)
         select gen_random_uuid(),
                case when g <= 4900 then $1 else gen_random_uuid() end,
                case when g % 500 = 0 then null else gen_random_uuid() end
         from generate_series(1, 5000) g`,
        [ownerId],
      );
      await s.client.query(
        "insert into bench_ai_projects (id, owner_id, tenant_id) values (gen_random_uuid(), $1, $2)",
        [ownerId, targetTenant],
      );
      await s.client.query("analyze bench_ai_projects");

      const chatBeforeSql =
        "select id from bench_ai_projects x where x.owner_id = $1 and x.tenant_id is not distinct from $2";

      const chatAfterSql =
        "select id from bench_ai_projects x where x.owner_id = $1 and ((x.tenant_id = $2) or (x.tenant_id is null and $2 is null))";

      for (const probeTenant of [targetTenant, null]) {
        const beforeRows = await s.rows(chatBeforeSql, [ownerId, probeTenant]);
        const afterRows = await s.rows(chatAfterSql, [ownerId, probeTenant]);

        expect(afterRows).toEqual(beforeRows);
      }

      const chatBefore = await explain(chatBeforeSql, [ownerId, targetTenant]);
      const chatAfter = await explain(chatAfterSql, [ownerId, targetTenant]);

      expect(
        collectNodeTypes(chatBefore.Plan).some((n) => n.startsWith("Seq Scan")),
      ).toBe(true);
      expect(
        collectNodeTypes(chatAfter.Plan).some((n) =>
          n.includes("bench_ai_projects_owner_tenant_idx"),
        ),
      ).toBe(true);
      expect(totalBuffers(chatAfter.Plan)).toBeLessThan(
        totalBuffers(chatBefore.Plan),
      );

      // --- 3. Task tenant-leading indexes (milestones_tenant_idx & iteration_snapshots_tenant_idx) ---
      await s.client.query(`
        create temp table bench_milestones (
          id uuid primary key,
          tenant_id uuid not null,
          project_id uuid not null,
          rank text not null
        ) on commit drop;
        create index bench_milestones_project_idx on bench_milestones (project_id, rank);
      `);

      const targetProject = crypto.randomUUID();

      await s.client.query(
        `insert into bench_milestones (id, tenant_id, project_id, rank)
         select gen_random_uuid(),
                case when g <= 20 then $1 else gen_random_uuid() end,
                case when g <= 20 then $2 else gen_random_uuid() end,
                lpad(g::text, 6, '0')
         from generate_series(1, 5000) g`,
        [tenantId, targetProject],
      );
      await s.client.query("analyze bench_milestones");

      const taskQuery =
        "select id from bench_milestones where tenant_id = $1 order by project_id, rank limit 20";

      const taskBefore = await explain(taskQuery, [tenantId]);

      await s.client.query(
        "create index bench_milestones_tenant_idx on bench_milestones (tenant_id, project_id, rank)",
      );
      await s.client.query("analyze bench_milestones");

      const taskAfter = await explain(taskQuery, [tenantId]);

      expect(
        collectNodeTypes(taskBefore.Plan).some((n) => n.startsWith("Seq Scan")),
      ).toBe(true);
      expect(
        collectNodeTypes(taskAfter.Plan).some((n) =>
          n.includes("bench_milestones_tenant_idx"),
        ),
      ).toBe(true);
      expect(totalBuffers(taskAfter.Plan)).toBeLessThan(
        totalBuffers(taskBefore.Plan),
      );
    } finally {
      await s.close();
    }
  });
});
