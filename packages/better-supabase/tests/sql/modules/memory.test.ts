import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { moduleBody, renderBlocks } from "../../../src/sql/render.ts";

const body = (modules: AnyBlocksConfig = {}) =>
  moduleBody("memory", { modules })!;

const rendered = (names: readonly string[], modules: AnyBlocksConfig = {}) =>
  renderBlocks([...names, "memory"], { modules })
    .filter((file) => file.module === "memory")
    .map((file) => file.contents)
    .join("\n");

describe("memory module", () => {
  it("owns the memory and message embedding tables", () => {
    const sql = body();

    expect(sql).toContain('create table "better_supabase"."memories" (');
    expect(sql).toContain(
      'create table "better_supabase"."memory_message_embeddings" (',
    );
    expect(sql).toContain("nulls not distinct");
    expect(sql).toContain("using hnsw");
  });

  it("keeps core memory under /memories without dot segments", () => {
    const sql = body();

    expect(sql).toContain("'^/memories(/[A-Za-z0-9._ -]+)*$'");
    expect(sql).toContain("'(^|/)[.]{1,2}(/|$)'");
  });

  it("implements the memory tool commands with version checks", () => {
    const sql = body();

    for (const name of [
      "memory_view",
      "memory_create",
      "memory_str_replace",
      "memory_insert",
      "memory_delete",
      "memory_rename",
    ]) {
      expect(sql).toContain(`function "better_supabase"."${name}"(`);
    }

    expect(sql).toContain("MEMORY_CONFLICT");
    expect(sql).toContain("MEMORY_AMBIGUOUS");
    expect(sql).toContain("MEMORY_NO_MATCH");
  });

  it("lets only admins change organization and record memory", () => {
    const sql = body();

    expect(sql).toContain("only admins change organization and record memory");
    expect(sql).toContain("v_scope in ('organization', 'record')");
    expect(sql).toContain("'memory.manage'");
  });

  it("caps content at maxContent and rejects a bad cap", () => {
    expect(body({ memory: { options: { maxContent: 500 } } })).toContain(
      'length("content") <= 500',
    );
    expect(() =>
      moduleBody("memory", {
        modules: { memory: { options: { maxContent: 0 } } },
      }),
    ).toThrow(/maxContent/);
  });

  it("skips temporary chats and cascades with ai-chat installed", () => {
    expect(body()).not.toContain("is_temporary");

    const both = rendered(["ai-chat"], { "ai-chat": {} });

    expect(both).toContain('"is_temporary"');
    expect(both).toContain(
      'references "better_supabase"."ai_chats" ("id") on delete cascade',
    );
  });

  it("pins embeddings to their model and returns ranks to signed-in callers", () => {
    const sql = body();

    expect(sql).toContain(
      'memories_embedding_model_check check ("embedding" is null or "embedding_model" is not null)',
    );
    expect(sql).toContain('"embedding_model" text not null,');
    expect(sql).toContain("MEMORY_MODEL_REQUIRED");
    expect(sql).toContain('t."embedding_model" = memory_search.model');
    expect(sql).toContain('x."embedding_model" = recall_ai_messages.model');
    expect(sql).toContain(
      'recall_ai_messages"(\n  tenant uuid,\n  query_embedding extensions.vector,\n  model text,',
    );
    expect(sql).toContain(
      "then jsonb_build_object('similarity', 1 - r.distance) else '{}'::jsonb end",
    );
    expect(sql).toContain(
      "then jsonb_build_object('similarity', 1 - f.distance) else '{}'::jsonb end",
    );
  });

  it("records each memory's origin and filters searches by it", () => {
    const sql = body();

    expect(sql).toContain(
      `memories_origin_check check ("origin" in ('user', 'agent', 'import', 'system'))`,
    );
    expect(sql).toContain(
      '"created_by" uuid references auth.users (id) on delete set null',
    );
    expect(sql).toContain("MEMORY_ORIGIN");
    expect(sql).toContain("only the service role writes system memory");
    expect(sql).toContain(
      `"origin" = case when memory_str_replace.origin = 'agent' then 'agent' else x."origin" end`,
    );
    expect(sql).toContain(
      'memory_search.origins is null or x."origin" = any(memory_search.origins)',
    );
  });

  it("puts hnsw.iterative_scan back after a vector search", () => {
    const sql = body();

    for (const name of ["memory_search", "recall_ai_messages"]) {
      const start = sql.indexOf(`function "better_supabase"."${name}"(`);

      const fn = sql.slice(
        start,
        sql.indexOf("$$;", sql.indexOf("as $$", start)),
      );

      expect(fn).toContain("volatile");
      expect(fn).not.toMatch(/^stable$/m);
      expect(fn).toContain(
        "set_config('hnsw.iterative_scan', coalesce(nullif(v_scan, ''), 'off'), true)",
      );
    }
  });

  it("keeps embedding writes to the service role", () => {
    const sql = body();

    for (const name of [
      "set_memory_embedding",
      "set_memory_embeddings",
      "pending_memory_embeddings",
      "set_ai_message_embedding",
    ]) {
      expect(sql).toMatch(
        new RegExp(
          `revoke execute on function "better_supabase"."${name}"\\([^)]*\\) from public, anon, authenticated;`,
        ),
      );
    }
  });

  it("scopes memory to a record through its subject", () => {
    const sql = body();

    expect(sql).toContain('"subject_type" text,');
    expect(sql).toContain('"subject_id" text,');
    expect(sql).toContain(
      "constraint bsb_memories_owner_check check (\"scope\" in ('organization', 'record') or \"owner_id\" is not null)",
    );
    expect(sql).toContain("constraint bsb_memories_subject_check");
    expect(sql).toContain(
      "v_subject_id := nullif(memory_view.ns ->> 'subject_id', '');",
    );
    expect(sql).toContain('x."subject_id" is not distinct from v_subject_id');
    expect(sql).toContain('"project_id", "subject_type", "subject_id", "path"');
  });

  it("rejects the record scope when the table has no subject columns", () => {
    const sql = body({
      memory: { columns: { memories: { subjectType: null, subjectId: null } } },
    });

    expect(sql).not.toContain('"subject_id"');
    expect(sql).toContain("\n    or v_scope = 'record'");
  });

  it("saves a category, a confidence and an expiry", () => {
    const sql = body();

    expect(sql).toContain(
      "category text default null,\n  confidence real default null,\n  expires_at timestamptz default null",
    );
    expect(sql).toContain("MEMORY_CONFIDENCE");
    expect(sql).toContain("MEMORY_CATEGORY");
    expect(sql).toContain(
      ", memory_save.category, memory_save.confidence, memory_save.expires_at, coalesce(memory_save.origin, 'user'), auth.uid())",
    );
  });

  it("weighs search by confidence and counts uses", () => {
    const sql = body();

    expect(sql).toContain('r.score * coalesce(t."confidence", 1) as score');
    expect(sql).toContain(
      'set "use_count" = t."use_count" + 1, "last_used_at" = now()',
    );
    expect(sql).toContain('x."expires_at" > now()');
  });

  it("soft deletes, restores and purges memories", () => {
    const sql = body();

    expect(sql).toContain(
      'update "better_supabase"."memories" x set "archived_at" = now(), "updated_at" = now()',
    );
    expect(sql).toContain('function "better_supabase"."memory_restore"(');
    expect(sql).toContain('function "better_supabase"."purge_memories"(');
    expect(sql).toContain(
      'where "path" is not null and "superseded_by" is null and "archived_at" is null;',
    );
    expect(sql).toContain(
      'set "archived_at" = coalesce(x."archived_at", now())',
    );
  });

  it("hard deletes and skips use counts when the columns are gone", () => {
    const sql = body({
      memory: {
        columns: {
          memories: {
            deletedAt: null,
            expiresAt: null,
            useCount: null,
            lastUsedAt: null,
            confidence: null,
            category: null,
          },
        },
      },
    });

    expect(sql).not.toContain("memory_restore");
    expect(sql).not.toContain("used as (");
    expect(sql).not.toContain('y."expires_at" > now()');
    expect(sql).toContain("as score\n    from (");
    expect(sql).toContain(
      'delete from "better_supabase"."memories" x\n  where',
    );
  });

  it("gives organization and record memory an owner with ns.private", () => {
    const sql = body();

    expect(sql).toContain(
      "v_private := coalesce((memory_view.ns ->> 'private')::boolean, false);",
    );
    expect(sql).toContain(
      "v_owner := case when v_scope in ('organization', 'record') and not v_private then null",
    );
    expect(sql).toContain(
      "or (v_owner is null and (v_scope not in ('organization', 'record') or v_private))",
    );
    expect(sql).toContain("if v_owner is null and not (");
    expect(sql).toMatch(
      /\("owner_id" = \(select auth\.uid\(\)\) and .*\) or \("owner_id" is null and /,
    );
  });

  it("lets personal memory have no tenant with options.tenant false", () => {
    const shared = body();

    expect(shared).toContain('"tenant_id" uuid not null,');
    expect(shared).toContain('x."tenant_id" = memory_view.tenant');

    const sql = body({ memory: { options: { tenant: false } } });

    expect(sql).toContain('"tenant_id" uuid,');
    expect(sql).toContain(
      'alter table "better_supabase"."memories" alter column "tenant_id" drop not null;',
    );
    expect(sql).toContain(
      'x."tenant_id" is not distinct from memory_view.tenant',
    );
    expect(sql).toContain(
      "or (memory_view.tenant is null and v_owner is null)",
    );
    expect(sql).toContain("(memory_view.tenant is null or ");
  });

  it("reads an owner's memory in a tenant only while the owner can read that tenant", () => {
    expect(body()).toContain(
      `("owner_id" = (select auth.uid()) and "tenant_id" = any(array(select better_supabase.tenant_ids_with('memory.read'))))`,
    );
    expect(body({ memory: { options: { tenant: false } } })).toContain(
      `("owner_id" = (select auth.uid()) and ("tenant_id" is null or "tenant_id" = any(array(select better_supabase.tenant_ids_with('memory.read')))))`,
    );
  });

  it("searches a list of namespaces of one tenant and one user", () => {
    const sql = body();

    const search = sql.slice(
      sql.indexOf(
        'create or replace function "better_supabase"."memory_search"',
      ),
    );

    expect(search).toContain("jsonb_typeof(memory_search.ns) = 'array'");
    expect(search).toContain("jsonb_array_length(v_list) not between 1 and 20");
    expect(search).toContain(
      "for v_ns in select e.value from jsonb_array_elements(v_list) e loop",
    );
    expect(search).toContain(
      "v_owner is not null and v_user is not null and v_owner <> v_user",
    );
    expect(search).toContain(
      "names another user than the namespaces before it",
    );
    // One tenant argument for every namespace: a list can't name another tenant.
    expect(search).not.toContain("v_ns->>'tenant'");
  });

  it("caps archival facts with options.maxItems", () => {
    expect(body()).not.toMatch(/offset \d/u);

    const sql = body({ memory: { options: { maxItems: 50 } } });

    expect(sql).toContain("offset 50");
    expect(sql).toContain(
      'y."tenant_id" is not distinct from memory_save.tenant and y."owner_id" is not distinct from v_owner',
    );
    expect(sql).toContain(
      'update "better_supabase"."memories" x set "archived_at" = now(), "updated_at" = now()',
    );
    expect(() => body({ memory: { options: { maxItems: 0 } } })).toThrow(
      "maxItems must be a positive whole number",
    );
  });

  it("purges one tenant's memories", () => {
    const sql = body();

    expect(sql).toContain(
      '"purge_memories"(retention_days integer default 30, batch integer default 1000, tenant uuid default null)',
    );
    expect(sql).toContain(
      'purge_memories.tenant is null or y."tenant_id" = purge_memories.tenant',
    );
  });
});
