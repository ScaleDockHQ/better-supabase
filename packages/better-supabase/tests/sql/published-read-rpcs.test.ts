import { describe, expect, it } from "vitest";

import { renderBlocks } from "../../src/sql/index.ts";

describe("published read RPCs, grants, RLS, and query index safety", () => {
  it("grants authenticated select and tenant RLS on tables read by published tasks-projects invoker RPCs while keeping iteration_cadences private", () => {
    const files = renderBlocks(["organizations", "tasks"], {
      dir: "supabase/schemas/_better_supabase",
      modules: { tasks: { options: { identifiers: "project" } } },
    });

    const tasksSql = files.find((file) =>
      file.path.endsWith("_tasks.sql"),
    )?.contents;

    expect(tasksSql).toBeDefined();

    for (const table of [
      "milestones",
      "iteration_snapshots",
      "task_identifiers",
    ]) {
      expect(tasksSql).toContain(
        `alter table "better_supabase"."${table}" enable row level security;`,
      );
      expect(tasksSql).toContain(
        `grant select on "better_supabase"."${table}" to authenticated;`,
      );
      expect(tasksSql).toMatch(
        new RegExp(
          `create policy\\s+"?(?:bsb_)?${table}_read"?\\s+on\\s+"better_supabase"\\."${table}"`,
        ),
      );
    }

    // Tenant-leading indexes support the tenant RLS checks for normal project members
    expect(tasksSql).toContain("milestones_tenant_idx");
    expect(tasksSql).toContain("iteration_snapshots_tenant_idx");

    // Intentionally private table stays locked: no authenticated select grant or select policy
    expect(tasksSql).toContain(
      'revoke all on "better_supabase"."iteration_cadences" from public, anon, authenticated;',
    );
    expect(tasksSql).not.toContain(
      'grant select on "better_supabase"."iteration_cadences" to authenticated;',
    );
    expect(tasksSql).not.toMatch(
      /create policy\s+"?iteration_cadences_read"?\s+on\s+"better_supabase"\."iteration_cadences"/,
    );
  });

  it("emits typed try_column_type role lookups in invitations without casting id to text", () => {
    const files = renderBlocks(
      ["organizations", "permissions", "invitations"],
      {
        dir: "supabase/schemas/_better_supabase",
        modules: { permissions: { model: "catalog" } },
      },
    );

    const invitationsSql = files.find((file) =>
      file.path.endsWith("_invitations.sql"),
    )?.contents;

    expect(invitationsSql).toBeDefined();
    expect(invitationsSql).not.toMatch(/\b[a-z_]+\."id"::text\s*=/);
    expect(invitationsSql).toContain("better_supabase.try_column_type(");
  });

  it("uses indexable notDistinct tenant filters in ai-chat without tenant is not distinct from", () => {
    const files = renderBlocks(["organizations", "ai-chat"], {
      dir: "supabase/schemas/_better_supabase",
    });

    const aiChatSql = files.find((file) =>
      file.path.endsWith("_ai_chat.sql"),
    )?.contents;

    expect(aiChatSql).toBeDefined();
    expect(aiChatSql).not.toMatch(
      /\b[a-z_]+\."(?:tenant_id|organization_id|tenant)"\s+is not distinct from\b/,
    );
  });

  it("emits direct numbering keys for block-managed legal-entity tables", () => {
    const files = renderBlocks(
      ["memberships", "permissions", "settings", "legal-entities", "invoices"],
      {
        dir: "supabase/schemas/_better_supabase",
        modules: { "legal-entities": { options: { on: ["invoices"] } } },
      },
    );

    const legalEntitiesSql = files.find((file) =>
      file.path.endsWith("_legal_entities.sql"),
    )?.contents;

    expect(legalEntitiesSql).toBeDefined();
    expect(legalEntitiesSql).toContain(
      'create unique index "invoices_tenant_id_direction_kind_identifier_key" on "better_supabase"."invoices"',
    );
    expect(legalEntitiesSql).not.toContain("pg_constraint");
    expect(legalEntitiesSql).not.toContain("pg_index");
  });
});
