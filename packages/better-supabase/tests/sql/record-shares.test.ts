import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../src/sql/index.ts";

const BLOCKS = [
  "updated-at",
  "memberships",
  "permissions",
  "audit",
  "outbox",
  "subjects",
  "tasks",
  "record-shares",
];

const LAYOUT = {
  subjects: {
    task: {
      table: "better_supabase.tasks",
      idType: "uuid",
      tenant: "tenant_id",
      title: "title",
      permissions: {
        read: "tasks.read",
        write: "tasks.write",
        share: "tasks.share",
      },
    },
  },
};

function render(blocks: readonly string[], layout: object = LAYOUT): string {
  return renderBlocks(blocks, layout)
    .map((file) => file.contents)
    .join("\n");
}

describe("record-shares", () => {
  const sql = render(BLOCKS);

  it("adds no policy to a table until a subject opts in", () => {
    const bare = render(["permissions", "memberships", "record-shares"], {});

    expect(bare).toContain("record_shares");
    expect(bare).not.toContain(
      'create policy bsb_record_shares_read on "public"',
    );
    expect(bare).not.toContain("create policy bsb_record_shares_write on");
  });

  it("opts in the tasks entity with permissive read and write-level update policies", () => {
    // Tasks folds the read share into its own read policy: one permissive
    // select policy per table. The update policy is the module's.
    expect(sql).toMatch(/shared_record_ids"?\('task', 'read'\)/);
    expect(sql).not.toMatch(
      /bsb_record_shares_read on "better_supabase"\."tasks"/,
    );
    expect(sql).toContain("create policy bsb_record_shares_write on");
    expect(sql).toMatch(/shared_record_ids"?\('task', 'write'\)/);
  });

  it("keeps the share policy an index condition on the id column", () => {
    expect(sql).toMatch(
      /"id" = any\(array\(select better_supabase\.try_column_type\(r,/,
    );
  });

  it("lets a write share through the edit check and never the delete", () => {
    expect(sql).toContain("better_supabase.record_shared(");

    const deleteTask = sql.slice(
      sql.indexOf("function better_supabase.delete_task("),
    );

    const body = deleteTask.slice(0, deleteTask.indexOf("$$;", 100));

    expect(body).not.toContain("record_shared");
  });

  it("keeps the share inside its tenant", () => {
    expect(sql).toContain("RECORD_SHARE_RECORD_NOT_FOUND");
    expect(sql).toContain("RECORD_SHARE_NOT_A_MEMBER");
    expect(sql).toContain("create trigger bsb_record_shares_guard");
  });

  it("refuses a share that is already past, a bad level and a share with oneself", () => {
    for (const code of [
      "RECORD_SHARE_EXPIRES_IN_PAST",
      "RECORD_SHARE_LEVEL_INVALID",
      "RECORD_SHARE_SELF",
      "RECORD_SHARE_FORBIDDEN",
    ]) {
      expect(sql).toContain(code);
    }
  });

  it("leaves tasks as it was without the module", () => {
    expect(
      render(BLOCKS.filter((name) => name !== "record-shares")),
    ).not.toContain("record_shared");
  });
});
