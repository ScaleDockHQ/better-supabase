import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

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
  "recurrence",
  "maintenance",
];

interface Plan {
  readonly id: string;
  readonly taskId?: string | null;
  readonly lastDoneAt?: string | null;
}

describe.skipIf(!live)("maintenance plans that open tasks", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("opens a task for a due plan and moves the plan on when it completes", async () => {
    const s = await BlockSession.open(pool);

    try {
      const owner = await s.user("maintenance-owner");
      await s.install(MODULES, {
        modules: { maintenance: { options: { workItems: "tasks" } } },
      });
      const org = await s.organization(owner);

      await s.service();

      const plan = await s.value<Plan>(
        "better_supabase.create_maintenance_plan($1, $2::jsonb)",
        [
          org,
          JSON.stringify({ title: "Filter swap", kind: "time", everyDays: 30 }),
        ],
      );

      await s.sql.queryRaw(
        "update better_supabase.maintenance_plans set next_due_at = now() - interval '1 day' where id = $1",
        [plan.id],
      );

      const made = await s.value<{ planId: string; taskId: string }[]>(
        "better_supabase.generate_maintenance_tasks($1)",
        [org],
      );

      expect(made).toHaveLength(1);
      expect(made[0]?.planId).toBe(plan.id);

      const taskId = made[0]?.taskId;

      const opened = await s.value<Plan>(
        "better_supabase.get_maintenance_plan($1)",
        [plan.id],
      );

      expect(opened.taskId).toBe(taskId);

      // A plan with an open task opens no second one.
      await expect(
        s.value<unknown[]>("better_supabase.generate_maintenance_tasks($1)", [
          org,
        ]),
      ).resolves.toStrictEqual([]);

      await s.sql.queryRaw(
        "update better_supabase.tasks set state = 'completed', closed_at = now() where id = $1",
        [taskId],
      );

      const done = await s.value<Plan & { nextDueAt: string }>(
        "better_supabase.get_maintenance_plan($1)",
        [plan.id],
      );

      expect(done.taskId ?? null).toBeNull();
      expect(done.lastDoneAt).not.toBeNull();
      expect(Date.parse(done.nextDueAt)).toBeGreaterThan(Date.now());
    } finally {
      await s.close();
    }
  });
});
