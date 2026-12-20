import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { Result } from "../../src/core/result.ts";
import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { createPipelines } from "../../src/blocks/pipelines/index.ts";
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
  "messaging",
  "tasks",
];

const layout = (
  claims?: Record<string, unknown>,
  hold?: Record<string, unknown>,
  needs?: Record<string, unknown>,
): BlockSqlLayout => ({
  subjects: withBlockSubjects({}, ["tasks"], {
    tasks: { tables: { projects: "work_projects" } },
  }),
  modules: {
    tasks: {
      tables: { projects: "work_projects" },
      options: {
        needs: needs ?? { kind: "blocks" },
        claims: { lease: 60, maxLease: 600, ...(claims ?? { next: "any" }) },
        ...(hold === undefined ? {} : { hold }),
      },
    },
  },
});

const hint = (result: Result<unknown>): string =>
  result.ok ? "ok" : (result.error.hint ?? result.error.message);

describe.skipIf(!live)("task coordination", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  /** An organization with an owner, two members and a team pipeline. */
  const setup = async (
    claims?: Record<string, unknown>,
    hold?: Record<string, unknown>,
    needs?: Record<string, unknown>,
  ) => {
    const s = await BlockSession.open(pool);
    const owner = await s.user("owner");
    const alice = await s.user("alice");
    const bob = await s.user("bob");
    await s.install(MODULES, layout(claims, hold, needs));
    const org = await s.organization(owner, { member: alice, member2: bob });
    const transport = sqlTransport(s.sql);
    const tasks = createTasks({ transport });
    const pipelines = createPipelines({ transport });
    const team = crypto.randomUUID();

    return { s, owner, alice, bob, org, tasks, pipelines, team };
  };

  const stages = async (
    env: Awaited<ReturnType<typeof setup>>,
  ): Promise<(key: string) => string> => {
    await env.s.as(env.alice);
    await env.tasks
      .create({
        organizationId: env.org,
        input: { title: "seed", teamId: env.team },
      })
      .orThrow();

    const {
      items: [pipeline],
    } = await env.pipelines
      .page({ organizationId: env.org, filters: { subjectType: ["task"] } })
      .orThrow();

    return (key) => pipeline?.stages.find((item) => item.key === key)?.id ?? "";
  };

  it("keeps a task unready until its prerequisites are completed", async () => {
    const env = await setup();

    try {
      const { s, tasks, org, team } = env;
      const stage = await stages(env);
      await s.as(env.owner);

      const make = (title: string, needs?: string[]) =>
        tasks
          .create({
            organizationId: org,
            input: { title, teamId: team },
            ...(needs === undefined ? {} : { needs }),
          })
          .orThrow();

      const schema = await make("Design schema");
      const api = await make("Build API", [schema.id]);
      const ui = await make("Build UI", [api.id]);

      expect(schema.waitingOn).toBe(0);
      expect(api.waitingOn).toBe(1);
      expect(ui.waitingOn).toBe(1);

      const ready = async () =>
        (
          await tasks
            .page({
              organizationId: org,
              filters: { ready: ["true"] },
              limit: 50,
            })
            .orThrow()
        ).items
          .map((task) => task.title)
          .toSorted();

      expect(await ready()).toEqual(["Design schema", "seed"]);

      const waiting = async () =>
        (
          await tasks
            .page({
              organizationId: org,
              filters: { waiting: ["true"] },
              limit: 50,
            })
            .orThrow()
        ).items
          .map((task) => task.title)
          .toSorted();

      expect(await waiting()).toEqual(["Build API", "Build UI"]);

      expect(hint(await tasks.claim({ taskId: api.id }))).toBe(
        "TASK_NOT_READY",
      );

      await tasks.complete({ taskId: schema.id }).orThrow();

      expect((await tasks.getTask(api.id).orThrow()).waitingOn).toBe(0);
      expect(await ready()).toEqual(["Build API", "seed"]);
      expect(await waiting()).toEqual(["Build UI"]);

      // A canceled prerequisite no longer blocks its dependents.
      await tasks
        .cancel({ taskId: api.id, stageId: stage("canceled") })
        .orThrow();

      expect((await tasks.getTask(ui.id).orThrow()).waitingOn).toBe(0);
      expect(await waiting()).toEqual([]);

      expect(
        hint(await tasks.setNeeds({ taskId: schema.id, needs: [ui.id] })),
      ).toBe("RELATION_CYCLE");
    } finally {
      await env.s.close();
    }
  });

  it("counts external blockers next to prerequisites, written by function or straight to the table", async () => {
    const env = await setup();

    try {
      const { s, tasks, org, team } = env;
      const stage = await stages(env);
      await s.as(env.owner);

      const make = (title: string, needs?: string[]) =>
        tasks
          .create({
            organizationId: org,
            input: { title, teamId: team },
            ...(needs === undefined ? {} : { needs }),
          })
          .orThrow();

      const waitingOn = async (id: string) =>
        (await tasks.getTask(id).orThrow()).waitingOn;

      const first = await make("First");
      const second = await make("Second");
      const last = await make("Last", [first.id, second.id]);

      expect(last.waitingOn).toBe(2);

      await s.value(
        "better_supabase.add_task_blocker($1, 'parts', 'order', 'o-1')",
        [last.id],
      );

      expect(await waitingOn(last.id)).toBe(3);

      await tasks.complete({ taskId: first.id }).orThrow();

      expect(await waitingOn(last.id)).toBe(2);

      await tasks
        .cancel({ taskId: second.id, stageId: stage("canceled") })
        .orThrow();

      expect(await waitingOn(last.id)).toBe(1);

      await s.value("better_supabase.release_task_blockers('order', 'o-1')");

      expect(await waitingOn(last.id)).toBe(0);

      await s.service();

      const [blocker] = await s.rows<{ id: string }>(
        "insert into better_supabase.task_blockers (tenant_id, task_id, kind, subject_type, subject_id) values ($1, $2, 'parts', 'order', 'o-2') returning id::text",
        [org, last.id],
      );

      await s.as(env.owner);

      expect(await waitingOn(last.id)).toBe(1);

      await s.service();
      await s.rows(
        "update better_supabase.task_blockers set released_at = now() where id = $1",
        [blocker!.id],
      );
      await s.as(env.owner);

      expect(await waitingOn(last.id)).toBe(0);

      const unblocked = await s.rows<{ n: number }>(
        "select count(*)::int as n from better_supabase.outbox_events where tenant_id = $1 and type = 'task.unblocked' and payload ->> 'taskId' = $2",
        [org, last.id],
      );

      expect(unblocked[0]!.n).toBe(2);
    } finally {
      await env.s.close();
    }
  });

  it("keeps canceled prerequisites blocking with needs.canceled blocks", async () => {
    const env = await setup(undefined, undefined, {
      kind: "blocks",
      canceled: "blocks",
    });

    try {
      const { s, tasks, org, team } = env;
      const stage = await stages(env);
      await s.as(env.owner);

      const first = await tasks
        .create({
          organizationId: org,
          input: { title: "First", teamId: team },
        })
        .orThrow();

      const last = await tasks
        .create({
          organizationId: org,
          input: { title: "Last", teamId: team },
          needs: [first.id],
        })
        .orThrow();

      await tasks
        .cancel({ taskId: first.id, stageId: stage("canceled") })
        .orThrow();

      expect((await tasks.getTask(last.id).orThrow()).waitingOn).toBe(1);

      // A closed task leaves the waiting list even while it still waits.
      await tasks
        .cancel({ taskId: last.id, stageId: stage("canceled") })
        .orThrow();

      const waiting = await tasks
        .page({
          organizationId: org,
          filters: { waiting: ["true"] },
          limit: 50,
        })
        .orThrow();

      expect(waiting.items).toEqual([]);
    } finally {
      await env.s.close();
    }
  });

  it("refuses a prerequisite from another organization", async () => {
    const env = await setup();

    try {
      const { s, tasks, org, team, owner } = env;
      const stranger = await s.user("stranger");
      const other = await s.organization(stranger);
      await s.as(owner);

      const mine = await tasks
        .create({ organizationId: org, input: { title: "Mine", teamId: team } })
        .orThrow();

      await s.as(stranger);

      const theirs = await tasks
        .create({ organizationId: other, input: { title: "Theirs" } })
        .orThrow();

      await s.as(owner);

      const refused = await tasks.setNeeds({
        taskId: mine.id,
        needs: [theirs.id],
      });

      expect(refused.ok).toBe(false);
    } finally {
      await env.s.close();
    }
  });

  it("claims with a lease, tells claimers apart and loses an expired claim", async () => {
    const env = await setup();

    try {
      const { s, tasks, org, team, alice, bob } = env;
      await stages(env);
      await s.as(alice);

      const make = (title: string) =>
        tasks
          .create({ organizationId: org, input: { title, teamId: team } })
          .orThrow();

      const one = await make("One");
      const two = await make("Two");

      const mine = await tasks
        .claim({ taskId: one.id, profile: { kind: "agent", name: "scout" } })
        .orThrow();

      expect(mine.claim.holderId).toBe(alice.id);
      expect(mine.claim.profile).toEqual({ kind: "agent", name: "scout" });
      expect(mine.task.claim?.holderId).toBe(alice.id);

      await s.as(bob);

      expect(hint(await tasks.claim({ taskId: one.id }))).toBe("TASK_CLAIMED");

      const next = await tasks.claimNext({ organizationId: org }).orThrow();

      expect(next?.task.id).not.toBe(one.id);
      expect(next?.claim.holderId).toBe(bob.id);

      // Nothing is left that bob or alice could claim except finished work.
      await tasks.claimNext({ organizationId: org }).orThrow();
      await tasks.claimNext({ organizationId: org }).orThrow();

      expect(
        await tasks.claimNext({ organizationId: org }).orThrow(),
      ).toBeUndefined();

      await s.as(alice);

      const renewed = await tasks
        .renew({ taskId: one.id, token: mine.claim.token, lease: 300 })
        .orThrow();

      expect(renewed.epoch).toBe(mine.claim.epoch);
      expect(
        hint(await tasks.renew({ taskId: one.id, token: crypto.randomUUID() })),
      ).toBe("TASK_CLAIM_LOST");

      await s.service();
      await s.rows(
        "update better_supabase.task_claims set expires_at = now() - interval '1 second' where task_id = $1",
        [one.id],
      );
      await s.as(alice);

      expect(
        hint(await tasks.renew({ taskId: one.id, token: mine.claim.token })),
      ).toBe("TASK_CLAIM_LOST");
      expect(
        hint(await tasks.release({ taskId: one.id, token: mine.claim.token })),
      ).toBe("TASK_CLAIM_LOST");

      await s.service();

      const expired = await s.value<number>(
        "better_supabase.expire_task_claims()",
      );

      expect(expired).toBeGreaterThanOrEqual(1);
      expect(two.id).not.toBe(one.id);

      await s.as(bob);
      const taken = await tasks.claim({ taskId: one.id }).orThrow();

      expect(taken.claim.epoch).toBeGreaterThan(mine.claim.epoch);

      const delegated = await tasks
        .delegate({ taskId: one.id, toUserId: alice.id })
        .orThrow();

      expect(delegated.assigneeIds).toContain(alice.id);
      expect(delegated.claim).toBeUndefined();
    } finally {
      await env.s.close();
    }
  });

  it("creates a plan in one transaction and refuses a bad one whole", async () => {
    const env = await setup();

    try {
      const { s, tasks, org, team, owner } = env;
      await s.as(owner);

      const made = await tasks
        .createPlan({
          organizationId: org,
          plan: [
            { key: "epic", title: "Epic", teamId: team },
            { key: "a", title: "A", teamId: team, parentId: { key: "epic" } },
            {
              key: "b",
              title: "B",
              teamId: team,
              parentId: { key: "epic" },
              needs: [{ key: "a" }],
            },
          ],
        })
        .orThrow();

      expect(made.tasks.map((task) => task.title)).toEqual(["Epic", "A", "B"]);
      expect(made.tasks[2]?.parentId).toBe(made.keys["epic"]);
      expect(made.tasks[2]?.waitingOn).toBe(1);

      const before = await tasks.count({ organizationId: org }).orThrow();

      const bad = await tasks.createPlan({
        organizationId: org,
        plan: [
          { title: "Fine", teamId: team },
          { title: "Needs a ghost", teamId: team, needs: [{ key: "ghost" }] },
        ],
      });

      expect(hint(bad)).toBe("TASK_PLAN_INVALID");
      expect(await tasks.count({ organizationId: org }).orThrow()).toEqual(
        before,
      );

      const tooMany = await tasks.createPlan({
        organizationId: org,
        plan: Array.from({ length: 101 }, (_, i) => ({ title: `T${i}` })),
      });

      expect(hint(tooMany)).toBe("TASK_PLAN_TOO_LARGE");
    } finally {
      await env.s.close();
    }
  });

  it("keeps the close note, fails a task and orders a lane", async () => {
    const env = await setup();

    try {
      const { s, tasks, org, team, alice } = env;
      const stage = await stages(env);
      await s.as(alice);

      const make = (title: string) =>
        tasks
          .create({ organizationId: org, input: { title, teamId: team } })
          .orThrow();

      const a = await make("A");
      const b = await make("B");
      const c = await make("C");

      await tasks.complete({ taskId: a.id, note: "shipped" }).orThrow();
      const closed = await tasks.getTask(a.id).orThrow();

      expect(closed).toMatchObject({
        state: "completed",
        closeReason: "completed",
        closeNote: "shipped",
      });

      await tasks.fail({ taskId: b.id, note: "no network" }).orThrow();

      expect(await tasks.getTask(b.id).orThrow()).toMatchObject({
        state: "canceled",
        closeReason: "failed",
        closeNote: "no network",
      });

      await tasks.reopen({ taskId: b.id, stageId: stage("todo") }).orThrow();

      expect((await tasks.getTask(b.id).orThrow()).closeNote).toBeUndefined();

      await tasks
        .move({ taskId: c.id, stageId: stage("todo"), beforeId: b.id })
        .orThrow();

      const lane = await tasks
        .page({ organizationId: org, filters: { open: ["true"] }, limit: 50 })
        .orThrow();

      const ranks = new Map(lane.items.map((task) => [task.id, task.rank]));

      expect(ranks.get(c.id)! < ranks.get(b.id)!).toBe(true);

      const moved = await tasks
        .moveMany({
          moves: [
            { taskId: b.id, stageId: stage("todo"), beforeId: c.id },
            { taskId: c.id, stageId: crypto.randomUUID() },
          ],
        })
        .orThrow();

      expect(moved.accepted).toHaveLength(1);
      expect(moved.rejected).toHaveLength(1);

      const times = await tasks.stageTimes(b.id).orThrow();

      expect(times.length).toBeGreaterThan(0);
    } finally {
      await env.s.close();
    }
  });

  it("puts a task on hold and releases it", async () => {
    const env = await setup();

    try {
      const { s, tasks, org, team, alice, bob } = env;
      await stages(env);
      await s.as(alice);

      const task = await tasks
        .create({ organizationId: org, input: { title: "Ask", teamId: team } })
        .orThrow();

      const held = await tasks
        .hold({
          taskId: task.id,
          kind: "question",
          note: "Which region?",
          askUserIds: [bob.id],
        })
        .orThrow();

      expect(held.holdKind).toBe("question");
      expect(held.heldAt).toBeDefined();
      expect(hint(await tasks.claim({ taskId: task.id }))).toBe("TASK_HELD");

      const released = await tasks.releaseHold({ taskId: task.id }).orThrow();

      expect(released.heldAt).toBeUndefined();
    } finally {
      await env.s.close();
    }
  });

  it("moves a task to a stage named by category on claim and on hold", async () => {
    const env = await setup(
      { next: "any", startStage: { category: "started" } },
      { stage: { category: "backlog" } },
    );

    try {
      const { s, tasks, org, team, alice } = env;
      const stage = await stages(env);
      await s.as(alice);

      const task = await tasks
        .create({ organizationId: org, input: { title: "Go", teamId: team } })
        .orThrow();

      const claimed = await tasks.claim({ taskId: task.id }).orThrow();

      expect(claimed.task.stageId).toBe(stage("in_progress"));

      const held = await tasks
        .hold({ taskId: task.id, kind: "question", note: "Why?" })
        .orThrow();

      expect(held.stageId).toBe(stage("backlog"));
    } finally {
      await env.s.close();
    }
  });

  it("reserves a delegated task for a profile and clears the reservation", async () => {
    const env = await setup();

    try {
      const { s, tasks, org, team, alice, bob } = env;
      await stages(env);
      await s.as(alice);

      const make = (title: string) =>
        tasks
          .create({ organizationId: org, input: { title, teamId: team } })
          .orThrow();

      const one = await make("One");
      const two = await make("Two");
      const three = await make("Three");
      const four = await make("Four");

      const reserved = await tasks
        .delegate({ taskId: one.id, toUserId: bob.id, toProfile: "scout" })
        .orThrow();

      expect(reserved.delegateProfile).toEqual({
        name: "scout",
        userId: bob.id,
      });

      await s.as(bob);

      // Only the reserved tasks of that profile come back under the filter.
      const picked = await tasks
        .claimNext({
          organizationId: org,
          filter: { delegateProfile: "scout" },
          profile: { kind: "agent", name: "scout" },
        })
        .orThrow();

      expect(picked?.task.id).toBe(one.id);
      expect(picked?.task.delegateProfile?.name).toBe("scout");

      // A person with write access takes a reserved task over and ends it.
      await s.as(alice);

      await tasks
        .delegate({ taskId: two.id, toUserId: bob.id, toProfile: "scout" })
        .orThrow();

      const taken = await tasks.claim({ taskId: two.id }).orThrow();

      expect(taken.task.delegateProfile).toBeUndefined();

      // Delegating again without a profile clears it.
      await tasks
        .delegate({ taskId: three.id, toUserId: bob.id, toProfile: "scout" })
        .orThrow();

      const again = await tasks
        .delegate({ taskId: three.id, toUserId: bob.id })
        .orThrow();

      expect(again.delegateProfile).toBeUndefined();

      // Unassigning the user clears it, and so does closing.
      await tasks
        .delegate({ taskId: four.id, toUserId: bob.id, toProfile: "scout" })
        .orThrow();

      await tasks.assign({ taskId: four.id, userIds: [alice.id] }).orThrow();

      expect(
        (await tasks.getTask(four.id).orThrow()).delegateProfile,
      ).toBeUndefined();

      await tasks
        .delegate({ taskId: four.id, toUserId: bob.id, toProfile: "scout" })
        .orThrow();
      await tasks.complete({ taskId: four.id }).orThrow();

      expect(
        (await tasks.getTask(four.id).orThrow()).delegateProfile,
      ).toBeUndefined();
    } finally {
      await env.s.close();
    }
  });

  it("runs before_task_close once on every closing path and lets it refuse", async () => {
    const env = await setup();

    try {
      const { s, tasks, org, team, alice } = env;
      const stage = await stages(env);

      await s.service();
      await s.rows(
        "create table public.close_log (task uuid, outcome text, note text)",
      );

      await s.rows(`create function public.before_task_close(t uuid, o text, n text)
        returns void language plpgsql as $$
        begin
          insert into public.close_log values (t, o, n);
          if n = 'refuse' then raise exception 'refused' using errcode = '23514'; end if;
        end $$`);

      await s.as(alice);

      const make = (title: string) =>
        tasks
          .create({ organizationId: org, input: { title, teamId: team } })
          .orThrow();

      const one = await make("One");
      const two = await make("Two");
      const three = await make("Three");
      const four = await make("Four");

      await tasks.complete({ taskId: one.id, note: "done" }).orThrow();
      await tasks.move({ taskId: two.id, stageId: stage("done") }).orThrow();

      await s.service();

      await s.rows(
        "update better_supabase.tasks set state = 'completed' where id = $1",
        [three.id],
      );

      const log = await s.rows<{ task: string; outcome: string; note: string }>(
        "select task, outcome, note from public.close_log order by outcome, task",
      );

      expect(log.filter((row) => row.task === one.id)).toEqual([
        { task: one.id, outcome: "completed", note: "done" },
      ]);
      expect(log.filter((row) => row.task === two.id)).toHaveLength(1);
      expect(log.filter((row) => row.task === three.id)).toHaveLength(1);

      // A hook that raises refuses the close, and keeps its own error.
      await s.as(alice);

      const refused = await tasks.cancel({ taskId: four.id, note: "refuse" });

      expect(refused.ok).toBe(false);
      expect((await tasks.getTask(four.id).orThrow()).closedAt).toBeUndefined();
    } finally {
      await env.s.close();
    }
  });

  it("refuses every new write to a read-only agent and a writable one meets the permission check", async () => {
    const env = await setup();

    try {
      const { s, tasks, org, team, alice } = env;
      await stages(env);
      await s.as(alice);

      const task = await tasks
        .create({
          organizationId: org,
          input: { title: "Guarded", teamId: team },
        })
        .orThrow();

      await s.as(alice, {
        act: { kind: "agent", sub: "scout", read_only: true },
      });

      expect(hint(await tasks.claim({ taskId: task.id }))).toBe(
        "ACTOR_READ_ONLY",
      );
      expect(hint(await tasks.claimNext({ organizationId: org }))).toBe(
        "ACTOR_READ_ONLY",
      );
      expect(
        hint(
          await tasks.hold({ taskId: task.id, kind: "question", note: "Why?" }),
        ),
      ).toBe("ACTOR_READ_ONLY");
      expect(
        hint(
          await tasks.createPlan({
            organizationId: org,
            plan: [{ key: "a", title: "A", teamId: team }],
          }),
        ),
      ).toBe("ACTOR_READ_ONLY");
      expect(
        hint(
          await tasks.moveMany({
            moves: [{ taskId: task.id, afterId: task.id }],
          }),
        ),
      ).toBe("ACTOR_READ_ONLY");

      await s.as(alice, {
        act: { kind: "agent", sub: "scout", read_only: false },
      });

      // The act claim carries no permissions of the subject, so a writable
      // agent passes the read-only guard and meets the permission check.
      expect(hint(await tasks.claim({ taskId: task.id }))).not.toBe(
        "ACTOR_READ_ONLY",
      );
    } finally {
      await env.s.close();
    }
  });

  it("limits claimNext to the caller's own tasks and keeps agents narrow", async () => {
    const env = await setup({});

    try {
      const { s, tasks, org, team, alice, bob } = env;
      await stages(env);
      await s.as(alice);

      const make = (title: string, assignee: string | undefined) =>
        tasks
          .create({
            organizationId: org,
            input: { title, teamId: team },
            ...(assignee === undefined ? {} : { assigneeIds: [assignee] }),
          })
          .orThrow();

      const forAlice = await make("For Alice", alice.id);
      const forBob = await make("For Bob", bob.id);
      const free = await make("Free", undefined);

      const first = await tasks.claimNext({ organizationId: org }).orThrow();

      expect(first?.task.id).toBe(forAlice.id);

      // Alice has nothing else assigned: the unassigned task stays out of reach.
      expect(
        await tasks.claimNext({ organizationId: org }).orThrow(),
      ).toBeUndefined();

      expect(
        hint(
          await tasks.claimNext({
            organizationId: org,
            filter: { assigneeId: bob.id },
          }),
        ),
      ).toBe("TASK_FILTER_FORBIDDEN");

      await s.as(bob);
      const second = await tasks.claimNext({ organizationId: org }).orThrow();

      expect(second?.task.id).toBe(forBob.id);

      // A person still claims an unassigned task by id.
      const byId = await tasks.claim({ taskId: free.id }).orThrow();

      expect(byId.claim.holderId).toBe(bob.id);
    } finally {
      await env.s.close();
    }
  });

  it("never lets an agent session widen the pick, under any option value", async () => {
    for (const next of ["assigned", "any"]) {
      const env = await setup({ next });

      try {
        const { s, tasks, org, team, alice, bob } = env;
        await stages(env);
        await s.as(alice);

        const mine = await tasks
          .create({
            organizationId: org,
            input: { title: "Mine", teamId: team },
            assigneeIds: [alice.id],
          })
          .orThrow();

        const free = await tasks
          .create({
            organizationId: org,
            input: { title: "Free", teamId: team },
          })
          .orThrow();

        await s.as(alice, {
          act: { kind: "agent", sub: "scout", read_only: false },
        });

        expect(
          hint(
            await tasks.claimNext({
              organizationId: org,
              filter: { assigneeId: bob.id },
            }),
          ),
        ).toBe("TASK_FILTER_FORBIDDEN");

        // The test session's act claim carries no permissions, so these
        // meet the read or permission check before the assignment check, and
        // a task the session can't read answers as missing. Either way an
        // agent never gets a claim on a task that is not its user's.
        expect(hint(await tasks.claim({ taskId: free.id }))).toMatch(
          /^TASK_(NOT_ASSIGNED|FORBIDDEN|NOT_FOUND)$/,
        );

        expect(hint(await tasks.claimNext({ organizationId: org }))).toMatch(
          /^TASK_(NOT_ASSIGNED|FORBIDDEN)$/,
        );

        expect(mine.id).toBeDefined();
      } finally {
        await env.s.close();
      }
    }
  });

  it("treats API keys and OAuth clients as agents only when claims.agents lists them", async () => {
    const sessions = {
      "api-key": { api_key: { id: "key-1", scopes: ["*"] } },
      "oauth-client": { client_id: "mcp-client", scope: "*" },
    };

    for (const [kind, claims] of Object.entries(sessions)) {
      for (const agents of [undefined, [kind]]) {
        const env = await setup({
          next: "any",
          ...(agents === undefined ? {} : { agents }),
        });

        try {
          const { s, tasks, org, team, alice } = env;
          await stages(env);
          await s.as(alice);

          const make = (title: string, assigneeIds?: string[]) =>
            tasks
              .create({
                organizationId: org,
                input: { title, teamId: team },
                ...(assigneeIds === undefined ? {} : { assigneeIds }),
              })
              .orThrow();

          const mine = await make("Mine", [alice.id]);
          const free = await make("Free");

          await s.as(alice, claims);

          // A person claims an unassigned task by id; an agent only its own.
          expect(hint(await tasks.claim({ taskId: free.id }))).toBe(
            agents === undefined ? "ok" : "TASK_NOT_ASSIGNED",
          );
          expect(hint(await tasks.claim({ taskId: mine.id }))).toBe("ok");
        } finally {
          await env.s.close();
        }
      }
    }
  });
});
