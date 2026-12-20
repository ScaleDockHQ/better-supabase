import { describe, expect, it } from "vitest";

import { renderBlocks } from "../app-columns.ts";

const body = (
  module: string,
  layout: Parameters<typeof renderBlocks>[1] = {},
  extra: readonly string[] = [],
): string =>
  renderBlocks([module, ...extra], layout)
    .filter((file) => file.module === module)
    .map((file) => file.contents)
    .join("\n");

describe("tasks module", () => {
  it("stores dueOn as a plain date column", () => {
    const sql = body("tasks");

    expect(sql).toMatch(/"due_on" date/u);
    expect(sql).toContain("(create_task.attrs ->> 'dueOn')::date");
    expect(sql).toContain("when 'dueOn' then");
  });

  it("adds the configured columns to the task events' payloads", () => {
    const sql = body(
      "tasks",
      {
        modules: {
          tasks: {
            events: {
              payload: {
                "task.created": { customerId: "customer_id" },
                "task.closed": { parentTaskId: "parent_id" },
              },
            },
          },
        },
      },
      ["outbox"],
    );

    expect(sql).toContain(
      `|| jsonb_build_object('customerId', v_row."customer_id"))`,
    );
    expect(sql).toContain(
      `|| jsonb_build_object('parentTaskId', new."parent_id"))`,
    );
    expect(() =>
      body("tasks", {
        modules: {
          tasks: { events: { payload: { "task.moved": { a: "b" } } } },
        },
      }),
    ).toThrow(
      `blocks.tasks.events.payload names "task.moved", which module "tasks" doesn't record`,
    );
  });

  it("checks the archive key in an invoker trigger only when the app names one", () => {
    const check = `'not allowed to archive or restore work items'`;
    const plain = body("tasks");

    expect(plain).not.toContain(check);
    expect(plain).not.toContain("bsb_task_archive_guard");

    const keyed = body("tasks", {
      modules: { tasks: { permissions: { archive: "tasks.manage" } } },
    });

    const archive = keyed.slice(
      keyed.indexOf("function better_supabase.bsb_task_archive_guard()"),
      keyed.indexOf(
        "execute function better_supabase.bsb_task_archive_guard()",
      ),
    );

    expect(archive).not.toContain("security definer");
    expect(archive).toContain(
      `if current_user in ('authenticated', 'anon') and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin'))`,
    );
    expect(archive).toContain(
      `and not coalesce(better_supabase.can('tenant', new."tenant_id", 'tasks.manage'), false) then`,
    );
    expect(archive).toContain(check);
    expect(archive).toContain(
      'for each row when (old."archived_at" is distinct from new."archived_at")',
    );

    const guard = keyed.slice(
      keyed.indexOf("function better_supabase.bsb_task_guard()"),
      keyed.indexOf("create trigger bsb_task_guard"),
    );

    expect(guard).not.toContain(check);
  });

  it("leaves out the lock when the app maps locked to null", () => {
    const kept = body("tasks");

    expect(kept).toContain('"locked" boolean not null default false');
    expect(kept).toContain("TASK_LOCKED");

    const left = body("tasks", {
      modules: { tasks: { columns: { items: { locked: null } } } },
    });

    expect(left).not.toContain('"locked"');
    expect(left).not.toContain("TASK_LOCKED");
    expect(left).toContain("'locked', null");
  });

  it("binds work items to pipelines per team with Linear's categories", () => {
    const pipelines = body("pipelines", {}, ["tasks"]);

    expect(pipelines).toContain(
      'create trigger bsb_pipeline_task before insert or update of "stage_id", "pipeline_id" on "better_supabase"."tasks"',
    );
    expect(pipelines).toContain('new."team_id"::text');
    expect(pipelines).toContain("('in_review', 'In review', 'started', 'open'");
    expect(pipelines).toContain("when 'canceled' then 'canceled'");
  });

  it("checks the create and delete keys and the author's delete", () => {
    const all = body("tasks");

    expect(all).toContain('x."created_by" = auth.uid() or');

    const keyed = body("tasks", {
      modules: {
        tasks: {
          permissions: { create: "task.create", delete: "task.delete" },
          options: { authorCanDelete: false },
        },
      },
    });

    expect(keyed).toContain("'task.create'");
    expect(keyed).toContain("'task.delete'");
    expect(keyed).not.toContain('x."created_by" = auth.uid() or');
  });

  it("keeps project progress defined when every live task is canceled", () => {
    const sql = body("tasks");

    expect(sql).toContain(
      `nullif(count(*) filter (where y."state" <> 'canceled'), 0)`,
    );
    expect(sql.match(/nullif\(count\(\*\) filter/g)?.length).toBeGreaterThan(1);
  });

  it("keeps an iteration's team on update and refuses another tenant's project", () => {
    const sql = body("tasks");

    expect(sql).toContain(
      `when upsert_iteration.attrs ? 'teamId' then (upsert_iteration.attrs ->> 'teamId')::uuid`,
    );
    expect(sql).toContain("TASK_PROJECT_NOT_FOUND");
    expect(sql).toContain("TASK_ITERATION_NOT_FOUND");
    expect(sql).toContain(`'projectId', v_src."project_id"`);
    expect(sql).toContain(`'iterationId', v_src."iteration_id"`);
    expect(sql).toContain(`'estimate', v_src."estimate"`);
    expect(sql).toContain(`'startAt', v_src."start_at"`);
    expect(sql).toContain(`'endAt', v_src."end_at"`);
  });

  it("gives a project a subject, events and the new columns", () => {
    const sql = body("tasks", {}, ["outbox"]);

    expect(sql).toContain("'project.created'");
    expect(sql).toContain("'iteration.deleted'");
    expect(sql).toContain('"description" text');
    expect(sql).toContain("archive_project");
    expect(sql).toContain("page_iterations");
    expect(sql).toContain(`v_filters ->> 'dueFrom'`);
    expect(sql).toContain("'subtasks'");
  });

  it("renders projects and iterations unless turned off", () => {
    const all = body("tasks");

    expect(all).toContain('references "better_supabase"."projects"');
    expect(all).toContain("upsert_iteration");

    const bare = body("tasks", {
      modules: { tasks: { tables: { projects: null, iterations: null } } },
    });

    expect(bare).not.toContain("upsert_project");
    expect(bare).not.toContain('references "better_supabase"."projects"');
  });

  it("caps assignees, notifies them and uses numbering when configured", () => {
    expect(
      body("tasks", { modules: { tasks: { options: { maxAssignees: 1 } } } }),
    ).toContain("cardinality(v_users) > 1");
    expect(body("tasks")).not.toContain("TASK_ASSIGNEES_LIMIT");
    expect(body("tasks", {}, ["notifications"])).toContain(
      "'type', 'task.assigned'",
    );
    expect(
      body(
        "tasks",
        {
          modules: {
            numbering: {
              options: {
                entities: { task: { period: "none", format: "ENG-{n}" } },
              },
            },
          },
        },
        ["numbering"],
      ),
    ).toContain("format_assigned_number('ENG-{n}'");
    expect(
      body(
        "tasks",
        {
          modules: {
            numbering: {
              options: {
                entities: {
                  task: {
                    period: "format",
                    format: "ENG-{n}",
                    formatFrom: { column: "public.organizations.task_format" },
                  },
                },
              },
            },
          },
        },
        ["numbering"],
      ),
    ).toContain(`format_assigned_number("better_supabase"."number_format"(`);
  });

  it("declares the assignee variables only for the notification and watch it renders", () => {
    const assignees = (sql: string): string =>
      sql.slice(
        sql.indexOf('function "better_supabase"."set_task_assignees"'),
        sql.indexOf('function "better_supabase"."archive_task"'),
      );

    const quiet = assignees(
      body("tasks", { modules: { tasks: { options: { notify: false } } } }, [
        "notifications",
      ]),
    );

    expect(quiet).toContain("v_users uuid[]");
    expect(quiet).not.toContain("v_new");
    expect(quiet).not.toContain("v_claims");

    const notified = assignees(body("tasks", {}, ["notifications"]));

    expect(notified).toContain("v_new uuid[];");
    expect(notified).toContain("v_claims text;");
  });

  it("rejects a bad assignee cap and renders nothing in custom mode", () => {
    expect(() =>
      body("tasks", { modules: { tasks: { options: { maxAssignees: -1 } } } }),
    ).toThrow(/maxAssignees/);
    expect(
      body("tasks", { modules: { tasks: { mode: "custom" } } }),
    ).not.toContain("create_task");
  });

  it("links files, repeats with extra columns and watches without a tenant column", () => {
    expect(
      body(
        "tasks",
        {
          modules: {
            attachments: {
              options: { path: "{organization_id}/{subject_type}/{id}" },
            },
          },
        },
        ["attachments"],
      ),
    ).toContain("TASK_ATTACHMENTS_PATH");
    expect(
      body(
        "tasks",
        {
          modules: {
            tasks: { options: { extraColumns: { severity: "text" } } },
          },
        },
        ["reminders"],
      ),
    ).toContain(`jsonb_build_object('fields', jsonb_build_object('severity'`);

    const watch = body(
      "tasks",
      {
        modules: {
          notifications: { columns: { subscriptions: { tenant: null } } },
        },
      },
      ["notifications"],
    );

    expect(watch).toContain("watch_task");
    expect(watch).not.toContain('and s."organization_id" = x.');
  });

  it("numbers a task inside its project when identifiers are per project", () => {
    const sql = body("tasks", {
      modules: { tasks: { options: { identifiers: "project" } } },
    });

    expect(sql).toContain("task_identifiers");
    expect(sql).toContain("remember_task_identifier");
    expect(sql).toContain("resolve_task_identifier");
    expect(sql).toContain("enable row level security");
  });

  it("skips project tables a second instance maps to null", () => {
    const sql = body("tasks", {
      modules: { tasks: { tables: { projects: null, iterations: null } } },
    });

    expect(sql).not.toContain("milestones");
    expect(sql).not.toContain("iteration_cadences");
    expect(sql).not.toContain("iteration_snapshots");
    expect(sql).not.toContain("task_identifiers");
  });

  it("leaves optional project columns out of the clone when they are unmapped", () => {
    const sql = body("tasks", {
      modules: {
        tasks: {
          columns: {
            projects: { description: null, startOn: null, targetOn: null },
            items: { startAt: null, endAt: null },
          },
        },
      },
    });

    expect(sql).toContain("clone_project");
    expect(sql).not.toContain('v_src."description"');
    expect(sql).not.toContain("clone_project.shift_days <> 0");
  });
});
