import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../../src/sql/render.ts";

const sqlOf = (
  modules: readonly string[] = ["bulk-actions"],
  options: Record<string, unknown> = {},
): string =>
  renderBlocks(modules, { modules: { "bulk-actions": { options } } })
    .filter((file) => file.module === "bulk-actions")
    .map((file) => file.contents)
    .join("\n");

describe("bulk module", () => {
  it("knows only the actions of installed blocks", () => {
    const bare = sqlOf();

    expect(bare).toContain("array[]::text[]");
    expect(bare).not.toContain("'tags.set'");

    const full = sqlOf([
      "bulk-actions",
      "tags",
      "state-machine",
      "relations",
      "trash",
    ]);

    expect(full).toContain(
      "array['tags.set', 'stateMachine.transition', 'relations.link', 'trash.trash']",
    );
    expect(full).toContain(
      'perform "better_supabase"."trash"(bulk_row.tenant, bulk_row.subject_type, bulk_row.subject_id);',
    );
    expect(full).toContain("when 'tags.set' then");
    expect(full).toContain('perform "better_supabase"."transition"(');
  });

  it("knows appTables.set when the app has tables", () => {
    const sql = renderBlocks(["bulk-actions"], {
      appTables: { tasks: { subject: { type: "task" } } },
    })
      .filter((file) => file.module === "bulk-actions")
      .map((file) => file.contents)
      .join("\n");

    expect(sql).toContain("array['appTables.set']");
    expect(sql).toContain(
      'perform public."app_table_set"(bulk_row.tenant, bulk_row.subject_type, bulk_row.subject_id, bulk_row.args);',
    );
  });

  it("calls an app's own actions", () => {
    const sql = sqlOf(["bulk-actions"], {
      actions: { "tasks.archive": "app.archive_task" },
    });

    expect(sql).toContain("when 'tasks.archive' then");
    expect(sql).toContain(
      `perform "app"."archive_task"(bulk_row.tenant, bulk_row.subject_type, bulk_row.subject_id, bulk_row.args);`,
    );
  });

  it("rejects bad action options and limits", () => {
    expect(() =>
      sqlOf(["bulk-actions", "tags"], { actions: { "tags.set": "app.x" } }),
    ).toThrow(/built-in/);
    expect(() =>
      sqlOf(["bulk-actions"], { actions: { archive: "app.x" } }),
    ).toThrow(/block\.method/);
    expect(() =>
      sqlOf(["bulk-actions"], { actions: { "tasks.archive": "app.x; drop" } }),
    ).toThrow(/schema\.function/);
    expect(() => sqlOf(["bulk-actions"], { actions: [] })).toThrow(
      /map action names/,
    );
    expect(() => sqlOf(["bulk-actions"], { limit: 0 })).toThrow(/limit/);
    expect(sqlOf(["bulk-actions"], { limit: 50 })).toContain(
      "more than 50 rows",
    );
  });

  it("enqueues background runs only with the queue block", () => {
    expect(sqlOf()).toContain("BULK_NO_JOBS");

    const jobs = sqlOf(["bulk-actions", "queue"]);

    expect(jobs).not.toContain("BULK_NO_JOBS");
    expect(jobs).toContain("queue => 'bulk-actions'");
  });

  it("runs background steps as the starting user and keeps them for the service role", () => {
    const sql = sqlOf();

    expect(sql).toContain("set local role authenticated;");
    expect(sql).toContain("execute format('set local role %I', v_role);");
    expect(sql).toMatch(
      /revoke execute on function "better_supabase"\."bulk_step"\(uuid, integer\) from public, anon, authenticated;/,
    );
    expect(sql).toContain('using ("created_by" = (select auth.uid()))');
  });
});
